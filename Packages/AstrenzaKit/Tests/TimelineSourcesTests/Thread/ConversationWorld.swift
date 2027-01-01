import AstrenzaCore
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import SyncCore

@testable import TimelineSources

/// A post's detail with relays that hold a conversation: `ConversationWalk` asks them, the store takes what they bring,
/// and `PostThreadFeed` reads it, one thing after another. A relay answers as `RangePager` pages it: the newest first,
/// and no more than its pages hold.
@MainActor
final class ConversationWorld {
  struct Relay {
    let url: RelayURL
    var events: [Event] = []
    /// Events in one page.
    var page = 50
    var isSilent = false
  }

  let store: PostThreadSourceTests.SharedStore
  let source = PostThreadSource()
  let opened: EventID
  /// The account's own, and by who reads there.
  var own: Relay
  var inboxes: [PublicKey: Relay] = [:]
  /// Found by id only.
  var elsewhere: [Event] = []
  private(set) var walk: ConversationWalk
  private(set) var questions: [ConversationWalk.Question] = []
  private(set) var lookups: [[EventID]] = []
  private var now = Instant.zero
  private let feed: PostThreadFeed

  init(opened: Event, stored: [Event] = [], own: [Event], cap: Int = 50, posts: Int = ConversationWalk.posts) {
    walk = ConversationWalk(posts: posts)
    self.opened = opened.id
    store = PostThreadSourceTests.SharedStore([opened] + stored)
    feed = PostThreadFeed(store: store)
    self.own = Relay(url: RelayURL("wss://own.example.com"), events: own, page: cap)
  }

  func inbox(of person: TestSigner, _ events: [Event], isSilent: Bool = false) {
    let relay = Relay(url: RelayURL("wss://inbox.example.com/\(inboxes.count)"), events: events, isSilent: isSilent)
    inboxes[person.publicKey] = relay
  }

  func read() async throws -> [ConversationWalk.Command] {
    source.take(try await feed.read(.id(opened), limit: walk.limit))
    return source.stored.map { walk.handle(.stored($0), now: now) } ?? []
  }

  /// Runs `input` and everything it leads to; the relays answer in the order they were asked.
  func run(_ input: ConversationWalk.Input) async throws {
    var commands = walk.handle(input, now: now)
    commands += try await read()
    while true {
      guard !commands.isEmpty else {
        guard let wake = walk.wake else {
          return source.lookupEnded(NoteLookupResult(failed: Set(walk.leftOut.map(PostName.id))))
        }
        now = max(now, wake)
        commands = walk.handle(.tick, now: now)
        continue
      }
      switch commands.removeFirst() {
      case .ask(let question):
        questions.append(question)
        let end = answer(question.spec)
        commands += try await read()
        commands += walk.handle(.ended(question, end), now: now)
      case .lookUp(let lookup):
        let ids = lookup.ids
        lookups.append(ids)
        let found = (own.events + inboxes.values.flatMap(\.events) + elsewhere).filter { ids.contains($0.id) }
        store.add(found)
        source.lookupEnded(NoteLookupResult(notFound: Set(ids.map(PostName.id)).subtracting(found.map(\.postName))))
        commands += try await read()
        commands += walk.handle(.lookedUp(lookup), now: now)
      case .learn(let people):
        commands += walk.handle(.learned(readable: Set(people).intersection(inboxes.keys)), now: now)
      }
    }
  }

  private func answer(_ spec: QuerySpec) -> QueryEnd {
    var reasons: [QueryPartialReason] = []
    let filter = Filter(kinds: spec.kinds, tagValues: spec.tags, since: spec.since, until: spec.until)
    func ask(_ relay: Relay, counts: Bool = true) {
      if relay.isSilent {
        if counts { reasons.append(.stopped(relay.url, .timeLimit)) }
        return
      }
      let held = relay.events.filter(filter.matches).sorted(by: Event.listedBefore)
      let sent = held.prefix(relay.page * spec.pages)
      store.add(Array(sent))
      if sent.count < held.count { reasons.append(.cut(relay.url, sent.last?.createdAt ?? 0)) }
    }
    if let relays = spec.relays {
      for relay in [own] + inboxes.values where relays.contains(relay.url) { ask(relay) }
    } else {
      ask(own)
      for person in spec.recipients { if let relay = inboxes[person] { ask(relay) } }
      for person in spec.others.prefix(QueryPlanner.otherRelayLimit) {
        if let relay = inboxes[person] { ask(relay, counts: false) }
      }
    }
    return reasons.isEmpty ? .complete : .partial(reasons)
  }

  var shown: [EventID] { source.thread?.replies.filter { $0.missing == nil }.map(\.id) ?? [] }
}
