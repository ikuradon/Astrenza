import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A sync that records what it was asked and publishes the states a test gives it.
actor FakeSync: AccountSync {
  private(set) var calls: [String] = []
  private(set) var mobileData: [Bool] = []
  private(set) var picturesWait: [Bool] = []
  private(set) var paths: [NetworkPathStatus] = []
  /// Mobile data and path calls in the order they came.
  private(set) var linkCalls: [String] = []
  private var state = SyncState()
  private var stateSubscribers: [Int: StateSubscriber] = [:]
  private var lastStateSubscriber = 0
  private var settleWaiters: [CheckedContinuation<Void, Never>] = []
  private var storedSubscribers: [AsyncStream<[Event]>.Continuation] = []
  /// Refresh marks sent (empty batches): the number of the last one.
  private(set) var marks = 0
  /// What `homeAuthors()` answers.
  var authors: [PublicKey]?
  /// One relay answers each pull and query at once, before the hold of the rest; a query with these.
  var answersPulls = false
  var answers = oneOfTwo
  /// When set, each refresh waits for `finishRefresh()`.
  var holdRefreshes = false
  private var heldRefreshes: [CheckedContinuation<Void, Never>] = []
  var heldRefreshCount: Int { heldRefreshes.count }
  /// When set, each gap fill waits for `finishFills()` before it marks its end.
  var holdFills = false
  private var heldFills: [CheckedContinuation<Void, Never>] = []
  var heldFillCount: Int { heldFills.count }
  /// When set, the next `states()` stream lists nothing until the sync publishes (`heldStates` counts them).
  var holdNextStates = false
  private(set) var heldStates = 0

  /// The events the app handed over, in order, and why the next ones are refused.
  private(set) var published: [Event] = []
  private var publishFailure: PublishError?
  private var takenBeforeFailure = 0

  func publish(_ event: Event) throws {
    if let publishFailure, takenBeforeFailure == 0 { throw publishFailure }
    takenBeforeFailure = max(0, takenBeforeFailure - 1)
    published.append(event)
    isNewest(event)
  }

  /// `count`: how many are still taken before that.
  func failPublishing(with error: PublishError?, after count: Int = 0) {
    (publishFailure, takenBeforeFailure) = (error, count)
  }

  var ownRelays = [pageRelay]
  /// What `check` answers, where each `broadcast` went, and what was discarded.
  var checks: [RelayURL: PostCheck] = [:]
  var (broadcasts, discarded): ([[RelayURL]], [EventID]) = ([], [])
  var broadcastRefusal: PublishError?

  /// What the relays say the newest of the account's records is, and of its lists of people.
  var newestRecords: [AccountRecord: NewestRecord] = [:]
  var newestLists: [EventCoordinate: NewestRecord] = [:]
  var listQuestions = 0

  var asked: Set<AccountRecord> = []
  /// The timelines with posts of their own opened, in order.
  var opened: [FakeOwnTimeline] = []
  /// What `unseenFollows()` answers, and how often it was asked.
  var unseen: (people: [PublicKey]?, asked: Int) = (nil, 0)
  var record = RelayRecord()

  /// What the sync signs with now, and the answers to its relays' questions.
  private(set) var signer: (any EventSigner)?
  private(set) var authAnswers: [AuthQuestionID: AuthAnswer] = [:]

  func setSigner(_ signer: (any EventSigner)?) { self.signer = signer }
  func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) { authAnswers[id] = answer }

  /// When set, `sendOutbox()` returns only after `finishOutbox()` or `stop()`.
  private let holdsOutbox: Bool
  private var heldOutboxes: [CheckedContinuation<Void, Never>] = []

  init(holdsOutbox: Bool = false) { self.holdsOutbox = holdsOutbox }

  func sendOutbox() async {
    calls.append("sendOutbox")
    if holdsOutbox, count("stop") == 0 { await withCheckedContinuation { heldOutboxes.append($0) } }
  }

  func finishOutbox() {
    for waiter in heldOutboxes { waiter.resume() }
    heldOutboxes = []
  }

  func discover() { calls.append("discover") }
  func launch() { calls.append("launch") }
  func startHome(discoversLater: Bool) { calls.append("startHome") }
  func homeOpened() { calls.append("homeOpened") }

  /// As the sync's, of two relays: one answers at once with `answersPulls`, the other once the refresh is not held.
  func pull() -> AsyncStream<RelayAnswers> {
    calls.append("refresh")
    let (stream, answers) = AsyncStream.makeStream(of: RelayAnswers.self)
    if answersPulls { answers.yield(Self.oneOfTwo) }
    Task {
      if holdRefreshes { await withCheckedContinuation { heldRefreshes.append($0) } }
      answers.yield(RelayAnswers(answered: Self.oneOfTwo.asked))
      answers.finish()
    }
    return stream
  }

  /// The gap rows on screen the app reported, in order.
  private(set) var gapsOnScreen: [[ClosedRange<Int64>]] = []

  func setGapsOnScreen(_ ranges: [ClosedRange<Int64>]) { gapsOnScreen.append(ranges) }

  /// As the sync's: the fill ends at once, with the gaps it holds, after marking the end of what it stored.
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult {
    calls.append("fillGap")
    if holdFills { await withCheckedContinuation { heldFills.append($0) } }
    store([])
    return GapFillResult(stops: [], gaps: state.gaps, mark: marks)
  }

  /// The slices of the end asked, and the posts the relays hold: each slice stores the ones in it.
  var slices: [ClosedRange<Int64>] = []
  var olderPosts: [Event] = []

  func finishRefresh() {
    for waiter in heldRefreshes { waiter.resume() }
    heldRefreshes = []
  }

  func finishFills() {
    for waiter in heldFills { waiter.resume() }
    heldFills = []
  }

  /// The note lookups asked for, with whether a tap allowed the full plan; every note but `heldNotes` fails.
  private(set) var noteLookups: [(ids: [PostName], tapped: Bool)] = []
  var heldNotes: [Event] = []
  func lookUpNotes(_ ids: [PostName], hints: [PostName: NoteHints], tapped: Bool) -> NoteLookupResult {
    noteLookups.append((ids, tapped))
    let held = heldNotes.filter { ids.contains(.id($0.id)) || ids.contains(Self.name(of: $0)) }
    answerStore?.add(held)
    if !held.isEmpty { store(held) }
    let found = Set(held.map(Self.name(of:)))
    return NoteLookupResult(found: found, failed: Set(ids).subtracting(found))
  }

  /// The authors whose profiles were asked for, one entry a lookup, and the profiles the relays hold.
  var profileLookups = (asked: [[PublicKey]](), held: [Event]())

  /// What the next queries of posts (kind 1 asked) and of anything else (a profile's lists) answer, in order; none
  /// left: complete, nothing stored, the coverage unchanged.
  var (postAnswers, otherAnswers): ([QueryAnswer], [QueryAnswer]) = ([], [])
  var (relayHints, relayCounts): ([PublicKey: RelayURL], [Int: Int]) = ([:], [:])
  /// What the relays asked find for a search, one after another.
  var searchFinds: [[Event]] = []
  /// What a relay holds: a posts query by tags brings what matches it of these, instead of the next answer.
  var relayPosts: [Event]?
  /// The account's own relays as Mentions asks them, one relay a query.
  var inbox: [RelayURL: InboxRelay] = [:]
  /// The queries asked, in order.
  private(set) var queries: [(spec: QuerySpec, readsLocal: Bool)] = []
  /// What `queryCoverage` answers; when a silent relay is left out, `coveredByTheOthers` if set.
  var covered: [ClosedRange<Int64>] = []
  var coveredByTheOthers: [ClosedRange<Int64>]?
  private(set) var coverageReads = 0
  /// Where the answers' events are also written, as the sync's store would before it announces them.
  var answerStore: RecordingStore?
  /// The store the account's messages are opened from, written likewise, and where people take messages.
  var messageStore: GRDBStore?
  var messageRelays: [PublicKey: [RelayURL]] = [:]
  /// When set, each query waits for `finishQueries()` before it answers.
  var holdQueries = false
  /// The same for the queries that ask for no posts: a person's lists.
  var holdListQueries = false
  /// Questions where people take messages wait for `releaseLookUps()`.
  var holdLookUps = false
  var heldLookUps: [CheckedContinuation<Void, Never>] = []
  private var heldQueries: [CheckedContinuation<Void, Never>] = []
  var heldQueryCount: Int { heldQueries.count }
  /// Lets the `count` queries held longest answer.
  func finishQueries(first count: Int) {
    for waiter in heldQueries.prefix(count) { waiter.resume() }
    heldQueries.removeFirst(min(count, heldQueries.count))
  }

  /// The questions for the account's own lists, apart from the other queries, and what stores the answer and tells it.
  var muteListQueries: [QuerySpec] = []
  var muteListAnswer: (@Sendable () -> [QueryUpdate])?
  var newerEmojiList: Event?

  func query(_ spec: QuerySpec, readsLocal: Bool) -> AsyncStream<QueryUpdate> {
    if spec.asksEveryOwnRelay, let answer = ownListAnswer(spec) { return answer }
    queries.append((spec, readsLocal))
    let (stream, continuation) = AsyncStream.makeStream(of: QueryUpdate.self)
    Task { await self.answer(spec, continuation) }
    return stream
  }

  private func answer(_ spec: QuerySpec, _ continuation: AsyncStream<QueryUpdate>.Continuation) async {
    let relay = spec.asksAgain ? spec.relays?.first : nil
    if spec.search != nil { for found in searchFinds { continuation.yield(.found(found)) } }
    let posts = spec.kinds.contains(1) || spec.kinds == [PostKinds.article]
    if answersPulls { continuation.yield(.answered(answers)) }
    if holdQueries || (holdListQueries && !posts) || relay.map({ inbox[$0]?.isSlow ?? false }) ?? false {
      await withCheckedContinuation { heldQueries.append($0) }
    }
    var answer = QueryAnswer()
    if let relay {
      answer = inboxAnswer(spec, relay)
    } else if posts, let relayPosts, !spec.tags.isEmpty {
      let filter = Filter(kinds: spec.kinds, tagValues: spec.tags, since: spec.since, until: spec.until)
      answer.events = relayPosts.filter(filter.matches)
    } else if posts, spec.tags["q"] == nil, !postAnswers.isEmpty {
      answer = postAnswers.removeFirst()
    }
    if !posts, !otherAnswers.isEmpty { answer = otherAnswers.removeFirst() }
    if !answer.events.isEmpty {
      answerStore?.add(answer.events)
      store(answer.events)
    }
    if let coverage = answer.coverage { covered = coverage }
    report(answer, to: continuation)
  }

  func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) async -> [ClosedRange<Int64>] {
    if spec.asksAgain, let relay = spec.relays?.first { return inboxCoverage(spec, relay) }
    coverageReads += 1
    if holdCoverage { await withCheckedContinuation { heldCoverage.append($0) } }
    return leavingOut.isEmpty ? covered : coveredByTheOthers ?? covered
  }

  /// When set, each coverage read waits for `releaseCoverage()`.
  var holdCoverage = false
  private var heldCoverage: [CheckedContinuation<Void, Never>] = []
  var heldCoverageCount: Int { heldCoverage.count }
  func releaseCoverage() {
    holdCoverage = false
    for waiter in heldCoverage { waiter.resume() }
    heldCoverage = []
  }

  func finishQueries() {
    (holdQueries, holdListQueries) = (false, false)
    for waiter in heldQueries { waiter.resume() }
    heldQueries = []
  }

  func storedEventsCountingMarks() -> StoredEvents {
    let (stream, continuation) = AsyncStream.makeStream(of: [Event].self)
    storedSubscribers.append(continuation)
    return StoredEvents(events: stream, marksBefore: marks)
  }

  /// Hands a batch to every stored-events subscriber, as the store would after inserting it (an empty one is the next
  /// refresh mark).
  func store(_ events: [Event]) {
    _ = try? messageStore?.insert(events.compactMap { VerifiedEvent(verifying: $0) }, from: nil)
    if events.isEmpty { marks += 1 }
    for subscriber in storedSubscribers { subscriber.yield(events) }
  }

  /// The timelines that follow the stored events: the first subscriber is the session's own activity.
  var storedSubscriberCount: Int { max(0, storedSubscribers.count - 1) }
  func stop() {
    calls.append("stop")
    finishOutbox()
  }

  func setNetworkPath(_ status: NetworkPathStatus) {
    paths.append(status)
    linkCalls.append("path \(status.available ? "up" : "down")")
  }

  func setMobileData(_ on: Bool, picturesWait: Bool, settles: Bool) {
    mobileData.append(on)
    self.picturesWait.append(picturesWait)
    linkCalls.append("mobile data \(on)")
  }
  func powerModeChanged() { calls.append("power") }
}

extension FakeSync {
  /// Like the sync's stream, it keeps only the newest state a consumer has not taken. It also knows how far each
  /// consumer got: a `for await` loop asks for the next state only after its body finished with the one before, so
  /// `statesSettled()` can wait until every state sent was dealt with, instead of waiting for some time.
  func states() -> AsyncStream<SyncState> {
    lastStateSubscriber += 1
    let id = lastStateSubscriber
    var subscriber = StateSubscriber()
    if holdNextStates {
      holdNextStates = false
      heldStates += 1
    } else {
      subscriber.pending = state
    }
    stateSubscribers[id] = subscriber
    // A consumer that drops the stream without ending it (a loop that returns) never asks again.
    let dropped = Dropped { Task { await self.endStateSubscriber(id) } }
    return AsyncStream {
      withExtendedLifetime(dropped) {}
      return await withTaskCancellationHandler {
        await self.nextState(for: id)
      } onCancel: {
        Task { await self.endStateSubscriber(id) }
      }
    }
  }

  /// Returns once every `states()` consumer took the last state published and asks for the next one, or ended: what
  /// the states published so far can change has changed.
  func statesSettled() async {
    guard !statesAreSettled else { return }
    await withCheckedContinuation { settleWaiters.append($0) }
  }

  private var statesAreSettled: Bool {
    stateSubscribers.values.allSatisfy { $0.ended || $0.waiter != nil }
  }

  private func nextState(for id: Int) async -> SyncState? {
    guard let subscriber = stateSubscribers[id], !subscriber.ended, !Task.isCancelled else {
      endStateSubscriber(id)
      return nil
    }
    if let pending = subscriber.pending {
      stateSubscribers[id]?.pending = nil
      return pending
    }
    return await withCheckedContinuation { continuation in
      stateSubscribers[id]?.waiter = continuation
      resumeSettleWaiters()
    }
  }

  private func endStateSubscriber(_ id: Int) {
    guard let subscriber = stateSubscribers[id], !subscriber.ended else { return }
    stateSubscribers[id] = StateSubscriber(ended: true)
    subscriber.waiter?.resume(returning: nil)
    resumeSettleWaiters()
  }

  private func resumeSettleWaiters() {
    guard statesAreSettled else { return }
    let waiters = settleWaiters
    settleWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> {
    calls.append("followLifecycle")
    return Task {}
  }

  func publish(_ change: @Sendable (inout SyncState) -> Void) {
    change(&state)
    for id in stateSubscribers.keys.sorted() {
      guard let subscriber = stateSubscribers[id], !subscriber.ended else { continue }
      if let waiter = subscriber.waiter {
        stateSubscribers[id]?.waiter = nil
        waiter.resume(returning: state)
      } else {
        stateSubscribers[id]?.pending = state
      }
    }
  }

  func count(_ call: String) -> Int { calls.filter { $0 == call }.count }
}

/// A `states()` consumer: the newest state it has not taken, and its request for the next one while it waits.
private struct StateSubscriber {
  var pending: SyncState?
  var waiter: CheckedContinuation<SyncState?, Never>?
  var ended = false
}

/// Runs `action` when the stream that holds it is released.
private final class Dropped: Sendable {
  let action: @Sendable () -> Void

  init(_ action: @escaping @Sendable () -> Void) { self.action = action }

  deinit { action() }
}
