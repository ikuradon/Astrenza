import HomeTimeline
import NostrKit
import RelayCore
import Store
import StoreCore
import Sync
import SyncCore

@testable import Astrenza

/// What the fake's queries answer.
extension FakeSync {
  /// How a query of the fake ends: the events stored (to the stored-events subscribers) before its end, the coverage
  /// `queryCoverage` answers from then on (`nil`: unchanged), and the end.
  struct QueryAnswer: Sendable {
    var events: [Event] = []
    var coverage: [ClosedRange<Int64>]?
    var end: QueryEnd = .complete
    /// The relays that are named to have answered.
    var answered: Set<RelayURL> = []
    /// Those that sent some of it, and from which second down they have more.
    var begun: [RelayURL: Int64] = [:]
    /// Only for a question that asks for one of these, where several are asked at once; `nil`: for the next one.
    var kinds: Set<Int>?
  }

  func report(_ answer: QueryAnswer, to continuation: AsyncStream<QueryUpdate>.Continuation) {
    if !answer.answered.isEmpty || !answer.begun.isEmpty {
      continuation.yield(.answered(RelayAnswers(answered: answer.answered, begun: answer.begun)))
    }
    continuation.yield(.ended(answer.end))
  }

  /// Where somebody writes.
  func relayHint(for author: PublicKey) -> RelayURL? { relayHints[author] }
  func setRelayHint(for author: PublicKey, _ relay: RelayURL) { relayHints[author] = relay }

  /// One of the account's own relays: what it holds and what it was asked for.
  struct InboxRelay: Sendable {
    var posts: [Event] = []
    /// Events one question brings at most.
    var limit = 1_000
    var isDown = false
    /// Each question waits as with `holdQueries`.
    var isSlow = false
    var covered: [ClosedRange<Int64>] = []
  }

  func setInbox(_ relay: RelayURL, _ change: @Sendable (inout InboxRelay) -> Void) {
    change(&inbox[relay, default: InboxRelay()])
  }

  /// As the sync's: the newest first, and the coverage of what it brought when it was cut.
  func inboxAnswer(_ spec: QuerySpec, _ url: RelayURL) -> QueryAnswer {
    let relay = inbox[url, default: InboxRelay()]
    guard !relay.isDown else { return QueryAnswer(end: .partial([.stopped(url, .stalled(.unreachable))])) }
    let filter = Filter(
      authors: spec.authors.isEmpty ? nil : spec.authors, kinds: spec.kinds, tagValues: spec.tags, since: spec.since,
      until: spec.until)
    let matching = relay.posts.filter(filter.matches).sorted(by: Event.listedBefore)
    let sent = Array(matching.prefix(relay.limit))
    let isCut = sent.count < matching.count
    let since = isCut ? (sent.last?.createdAt ?? spec.since) + 1 : spec.since
    inbox[url, default: InboxRelay()].covered = ClosedRange.merged(relay.covered + [since...(spec.until ?? since)])
    return QueryAnswer(events: sent, end: isCut ? .partial([.stopped(url, .stalled(.pageBudget))]) : .complete)
  }

  func inboxCoverage(_ spec: QuerySpec, _ url: RelayURL) -> [ClosedRange<Int64>] {
    let window = spec.since...(spec.until ?? .max)
    return (inbox[url]?.covered ?? []).filter { $0.overlaps(window) }.map { $0.clamped(to: window) }
  }

  /// As the sync's: an empty batch marks the end of what it stored; returns its number.
  func markStored() -> Int {
    store([])
    return marks
  }

  /// Discovery finished with the fixture's account summary.
  func finishDiscovery(account: PublicKey = FixtureData.account) {
    publish {
      $0.discovery.phase = .finished
      $0.discovery.account = FixtureData.summary(account)
    }
  }

  /// `updates`: what the question says then; without its end, a relay is still waited for.
  func setMuteListAnswer(telling updates: [QueryUpdate] = [.ended(.complete)], _ store: @escaping @Sendable () -> Void)
  {
    muteListAnswer = {
      store()
      return updates
    }
  }

  /// What a relay has when the emoji list is asked for alone, as the sheet does.
  func setNewerEmojiList(_ list: Event) { newerEmojiList = list }

  /// nil: not the list of mutes, which the session asks for with the others, and not that of emoji.
  func ownListAnswer(_ spec: QuerySpec) -> AsyncStream<QueryUpdate>? {
    var updates: [QueryUpdate] = [.ended(.complete)]
    if spec.kinds.contains(MuteItem.listKind) {
      muteListQueries.append(spec)
      updates = muteListAnswer?() ?? updates
    } else if spec.kinds == [EmojiLists.listKind] {
      if let list = newerEmojiList {
        answerStore?.add([list])
        updates.insert(.stored([list]), at: 0)
      }
      newerEmojiList = nil
    } else {
      return nil
    }
    return AsyncStream { continuation in
      for update in updates { continuation.yield(update) }
    }
  }

  func homeAuthors() -> [PublicKey]? { authors }

  func unseenFollows() -> [PublicKey]? {
    unseen.asked += 1
    return unseen.people
  }

  static let pageRelay = RelayURL("wss://relay.example.com")

  func setRelayProfiles(_ profiles: [Event]) { profileLookups.held = profiles }
  func lookUpProfiles(_ authors: [PublicKey], for place: IndexLookups.Place) -> ProfileLookupResult {
    profileLookups.asked.append(authors)
    let found = profileLookups.held.filter { authors.contains($0.pubkey) }
    if !found.isEmpty {
      answerStore?.add(found)
      store(found)
    }
    let people = Set(found.map(\.pubkey))
    return ProfileLookupResult(found: people, notFound: Set(authors).subtracting(people))
  }

  /// What a lookup asks for `event` by: an article by its address.
  static func name(of event: Event) -> PostName { event.articleAddress.map(PostName.address) ?? .id(event.id) }

  /// The posts queries asked (kind 1 among their kinds), but for those that name the post they quote.
  var postQueries: [QuerySpec] { queries.map(\.spec).filter { $0.kinds.contains(1) && $0.tags["q"] == nil } }

  func setHoldFills(_ hold: Bool) { holdFills = hold }
  func setHoldNextStates(_ hold: Bool) { holdNextStates = hold }
  func writeRelays() -> [RelayURL] { ownRelays }
  func setWriteRelays(_ relays: [RelayURL]) { ownRelays = relays }
  func setAuthors(_ authors: [PublicKey]?) { self.authors = authors }
  func setHoldRefreshes(_ hold: Bool) { holdRefreshes = hold }
  func setAnswersPulls(_ answers: Bool) { answersPulls = answers }
  func setPostAnswers(_ answers: [QueryAnswer]) { postAnswers = answers }
  func setOtherAnswers(_ answers: [QueryAnswer]) { otherAnswers = answers }

  func nextOther(to spec: QuerySpec) -> QueryAnswer? {
    let next = otherAnswers.firstIndex { $0.kinds.map { !$0.isDisjoint(with: spec.kinds) } ?? true }
    return next.map { otherAnswers.remove(at: $0) }
  }

  func setHeldNotes(_ notes: [Event]) { heldNotes = notes }
  func setRelayPosts(_ posts: [Event]?) { relayPosts = posts }
  /// What the relays have of a question by tags, or for what somebody wrote in a time of which the profile hears nothing;
  /// `nil`: of any other, or when the test said nothing of them.
  func heldPosts(_ spec: QuerySpec) -> [Event]? {
    guard let relayPosts, !spec.tags.isEmpty || !(spec.recordsCoverage || spec.authors.isEmpty) else { return nil }
    let authors = spec.tags.isEmpty ? spec.authors : nil
    let filter = Filter(
      authors: authors, kinds: spec.kinds, tagValues: spec.tags, since: spec.since, until: spec.until)
    return relayPosts.filter(filter.matches)
  }

  func setSearchFinds(_ finds: [[Event]]) { searchFinds = finds }
  func setAnswerStore(_ store: RecordingStore) { answerStore = store }
  func setMessageStore(_ store: GRDBStore) { messageStore = store }
  func setMessageRelays(of person: PublicKey, _ relays: [RelayURL]) { messageRelays[person] = relays }
  func setHoldQueries(_ hold: Bool) { holdQueries = hold }
  func setHoldListQueries(_ hold: Bool) { holdListQueries = hold }
  func setHoldCoverage(_ hold: Bool) { holdCoverage = hold }
  func setCovered(_ ranges: [ClosedRange<Int64>]) { covered = ranges }
  func setCoveredByTheOthers(_ ranges: [ClosedRange<Int64>]) { coveredByTheOthers = ranges }
}

// Wrapped messages: the outbox is the messages' store, as the sync's is, and the test says what a relay did.
extension FakeSync {
  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] {
    if holdLookUps { await withCheckedContinuation { heldLookUps.append($0) } }
    return messageRelays.filter { people.contains($0.key) }
  }

  func setHoldLookUps(_ hold: Bool) { holdLookUps = hold }

  func releaseLookUps() {
    holdLookUps = false
    for held in heldLookUps { held.resume() }
    heldLookUps = []
  }

  func publish(wrap: Event) throws {
    let relays = MessageRoutes.receiver(of: wrap).flatMap { messageRelays[$0] } ?? [Self.pageRelay]
    let entry = OutboxEntry(
      event: wrap, createdAt: wrap.createdAt, relays: relays.map { OutboxRelay(relay: $0) }, isPlanned: true,
      account: signingAccount)
    guard let verified = VerifiedEvent(verifying: wrap) else { throw PublishError.notVerified }
    _ = try messageStore?.insert(verified, outbox: entry, dropping: [])
    store([wrap])
    publish { $0.outbox[wrap.id] = OutboxItem(entry) }
  }

  /// Every relay took the wraps for this person, or refused them.
  func finishWraps(for person: PublicKey, refused: Bool = false) throws {
    guard let account = signingAccount, let messageStore else { return }
    for var entry in try messageStore.outbox(account: account) where MessageRoutes.receiver(of: entry.event) == person {
      if refused {
        for index in entry.relays.indices { entry.relays[index].progress = .refused }
        try messageStore.saveOutbox(entry)
      } else {
        try messageStore.removeOutbox(entry.id)
      }
      let item = refused ? OutboxItem(entry) : nil
      publish { [id = entry.id] in $0.outbox[id] = item }
    }
  }
}

extension FakeSync {
  var signingAccount: PublicKey? { signer?.publicKey }

  func newest(_ record: AccountRecord) -> NewestRecord {
    asked.insert(record)
    return newestRecords[record] ?? .unknown(silent: [])
  }

  func setNewest(_ record: AccountRecord, _ answer: NewestRecord) { newestRecords[record] = answer }

  /// As the sync, which reads its store besides what the relays say: what the app wrote is the newest from now on.
  func isNewest(_ event: Event) {
    guard let record = AccountRecord(rawValue: event.kind), newestRecords[record] != nil else { return }
    newestRecords[record] = .newest(event)
  }

  func newest(_ list: EventCoordinate) -> NewestRecord { newestLists[list] ?? .unknown(silent: []) }

  func setNewest(_ list: EventCoordinate, _ answer: NewestRecord) { newestLists[list] = answer }

  /// All relays answer after a moment. As the sync's, a question that is cut off has no answer.
  func refreshPeopleLists(_ came: @Sendable () async -> Void) async -> [RelayURL]? {
    listQuestions += 1
    do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
    return []
  }
}
