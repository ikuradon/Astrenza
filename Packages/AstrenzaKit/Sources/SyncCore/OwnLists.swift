import AstrenzaCore
import NostrKit
import RelayCore

// The account's own lists (docs/spec.md, "Relays and data"; decision 0005, section 2, "Relay choice"): the mute list, the
// emoji, the lists of people. Each is replaced as a whole and its newest version can be on any one of the account's
// relays, where another app left it: three of them may all hold an old one, which would then be the app's.

extension QuerySpec {
  /// A question for the account's own lists of these kinds, to every relay it writes to or reads from. The store keeps
  /// the newest version of each, whoever sends it.
  public static func ownLists(
    _ kinds: [Int], of account: PublicKey, tags: [String: [String]] = [:], pages: Int = 1
  ) -> QuerySpec {
    var spec = QuerySpec(authors: [account], kinds: kinds, tags: tags, pages: pages, recordsCoverage: false)
    spec.asksEveryOwnRelay = true
    return spec
  }

  /// How far ahead of this device's clock a version of an own list may be dated, in seconds: by another device.
  public static let ownListLead: Int64 = 365 * 24 * 3600

  /// The question itself, whichever relays it names: those change as relays connect and fail.
  var ofAnyRelay: QuerySpec {
    var spec = self
    spec.relays = nil
    return spec
  }

  /// The newest second asked for when the spec names none.
  func newestSecond(at unixNow: Int64) -> Int64 { asksEveryOwnRelay ? unixNow + Self.ownListLead : unixNow }
}

extension QueryPlanner {
  /// Of the account's relays for its own lists. A list may name any number of relays; nobody has as many in use.
  public static let everyOwnRelayLimit = 20
  /// A relay that answered the same question for own lists so short a time ago is not asked again: a pull right after the
  /// start, or in one list after the other.
  static let ownListRest = Interval.seconds(15)

  /// Every relay the account writes to or reads from, by the newest of `lists`, those in `open` first. Never an index
  /// relay, and none of `unavailable`.
  public static func everyOwnRelay(
    of account: PublicKey, lists: [Event], open: Set<RelayURL> = [], unavailable: Set<RelayURL> = []
  ) -> [RelayURL] {
    let named = PublishPlanner.writeRelays(of: account, lists: lists) + ReadRule.readRelays(of: account, lists: lists)
    let usable = RouteDiscovery.unique(named).filter { !BootstrapRelays.isIndex($0) && !unavailable.contains($0) }
    return Array((usable.filter(open.contains) + usable.filter { !open.contains($0) }).prefix(everyOwnRelayLimit))
  }

  /// The relays of a question for the account's own lists: on mobile data the open ones alone, but never fewer than any
  /// other question about the account asks.
  static func ownListRelays(of account: PublicKey, _ input: Input) -> [RelayURL] {
    let own = everyOwnRelay(of: account, lists: input.lists, open: input.open, unavailable: input.unavailable)
    let asked = input.mobileData ? own.filter(input.open.contains) : own
    return Array(RouteDiscovery.unique(relays(for: account, input) + asked).prefix(everyOwnRelayLimit))
  }
}

extension SyncMachine {
  /// The own read relays in the home plan count as open for such a question: Home connects to them and stays. Right after
  /// a start on mobile data nothing else would be open yet.
  func forOwnLists(_ input: QueryPlanner.Input, _ spec: QuerySpec) -> QueryPlanner.Input {
    guard spec.asksEveryOwnRelay else { return input }
    var input = input
    input.asksEveryOwnRelay = true
    input.open.formUnion(plan.relays.filter(ownReadRelays.contains))
    return input
  }

  /// `planned` without the relays that answered the same question for own lists a moment ago.
  func withoutRested(
    _ planned: [(relay: RelayURL, authors: [PublicKey])], _ spec: QuerySpec
  ) -> [(relay: RelayURL, authors: [PublicKey])] {
    guard spec.asksEveryOwnRelay, let answers = queries.ownListAnswers[spec.ofAnyRelay] else { return planned }
    return planned.filter { entry in
      answers[entry.relay].map { now - $0 >= QueryPlanner.ownListRest } ?? true
    }
  }

  mutating func noteOwnListAnswer(of relay: RelayURL, to spec: QuerySpec?) {
    guard let spec, spec.asksEveryOwnRelay else { return }
    queries.ownListAnswers[spec.ofAnyRelay, default: [:]][relay] = now
  }

  func timeLimit(of query: QueryID) -> Interval { queries.queries[query]?.spec.timeLimit ?? config.queryTimeLimit }
}
