import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

struct RangePagerTests {
  static let busy = TestSigner(label: "relaycore-range-busy")
  static let sparse = TestSigner(label: "relaycore-range-sparse")
  static let relay = RelayURL("wss://range.example")
  static let filter = Filter(authors: [busy.publicKey, sparse.publicKey], kinds: [1])
  static let busyNotes = (0..<20).map { busy.sign(createdAt: 1900 - Int64($0 * 10), kind: 1, content: "busy \($0)") }
  static let sparseNotes = [sparse.sign(createdAt: 500, kind: 1, content: "sparse")]

  /// Room for one author per REQ.
  static var narrow: EffectiveLimits {
    var information = RelayInformation()
    information.maxMessageLength = 200
    return EffectiveLimits(information: information, learned: LearnedLimits())
  }

  /// Runs the pager against the relay, answering each piece's fetch in turn.
  static func run(_ pager: inout RangePager, _ relay: PagedRelay) -> [RangePager.Command] {
    var commands: [RangePager.Command] = []
    var pending = pager.handle(.start)
    while !pending.isEmpty {
      let command = pending.removeFirst()
      commands.append(command)
      if case .fetch(let piece, let page) = command {
        let (events, outcome) = relay.answer(page)
        pending += pager.handle(.page(piece: piece, events, outcome))
      }
    }
    return commands
  }

  @Test func eachPlannedPieceIsPagedOnItsOwn() {
    var pager = RangePager(relay: Self.relay, filter: Self.filter, until: 2000, pageLimit: 5, limits: Self.narrow)
    #expect(pager.pieces.count == 2)
    #expect(pager.pieces.allSatisfy { $0.filter.authors?.count == 1 })
    let commands = Self.run(&pager, PagedRelay(events: Self.busyNotes + Self.sparseNotes))
    #expect(pager.seen == Set((Self.busyNotes + Self.sparseNotes).map(\.id)))
    let completed = commands.compactMap { if case .completed(let interval) = $0 { interval } else { nil } }
    #expect(completed == [CoverageInterval(relay: Self.relay, shape: Self.filter.shape, since: 0, until: 2000)])
    #expect(pager.status == .done)
  }

  @Test func oneStalledPieceStallsTheRange() {
    var pager = RangePager(relay: Self.relay, filter: Self.filter, until: 2000, pageLimit: 5, limits: Self.narrow)
    var relay = PagedRelay(events: Self.busyNotes + Self.sparseNotes)
    relay.hints = { returned, _ in returned.contains { $0.pubkey == Self.sparse.publicKey } ? [.more] : nil }
    let commands = Self.run(&pager, relay)
    #expect(!commands.contains { if case .completed = $0 { true } else { false } })
    #expect(pager.status == .stalled(.relayHasMore))
  }

  @Test func anOpenAuthPromptStallsTheRange() {
    var pager = RangePager(relay: Self.relay, filter: Self.filter, until: 2000, pageLimit: 5, limits: Self.narrow)
    _ = pager.handle(.start)
    #expect(pager.handle(.authPending) == [.stalled(.auth)])
    #expect(pager.status == .stalled(.auth))
    #expect(pager.handle(.page(piece: 0, [], RequestOutcome(ends: [.eose(hints: [.finish])]))).isEmpty)
  }

  @Test func limitsThatChangeAfterPlanningStallTheRange() {
    let open = EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    for information in [RelayInformation(maxLimit: 3), RelayInformation(maxMessageLength: 180)] {
      var pager = RangePager(relay: Self.relay, filter: Self.filter, until: 2000, pageLimit: 5, limits: open)
      _ = pager.handle(.start)
      #expect(pager.handle(.limits(open)).isEmpty, "unchanged limits change nothing")
      let changed = EffectiveLimits(information: information, learned: LearnedLimits())
      #expect(pager.handle(.limits(changed)) == [.stalled(.limitsChanged)])
    }
  }

  @Test func withoutLimitsTheFilterIsOnePiece() {
    let limits = EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    let pager = RangePager(relay: Self.relay, filter: Self.filter, until: 2000, pageLimit: 5, limits: limits)
    #expect(pager.pieces.count == 1)
  }

  @Test func kindClassesArePagedApart() {
    let limits = EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())
    let home = Filter(authors: [Self.busy.publicKey], kinds: [1, 7])
    let pager = RangePager(
      relay: Self.relay, filter: home, until: 2000, pageLimit: 5, limits: limits, splitKindClasses: true)
    #expect(pager.pieces.map(\.filter.kinds) == [[1], [7]])
  }

  @Test func aFilterThePlannerRefusesStallsAtOnce() {
    var pager = RangePager(
      relay: Self.relay, filter: Filter(authors: [Self.busy.publicKey]), until: 2000, pageLimit: 5,
      limits: Self.narrow)
    #expect(pager.handle(.start) == [.stalled(.refused("planning: filterWithoutKinds"))])
  }
}
