import CoreGraphics
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// Somebody who joins a row of Mentions while it shows, or goes from it, in the real list (docs/spec.md, "Mentions").
@MainActor @Suite(.serialized)
struct MentionsJoinTests {
  private typealias Fix = HomeFixtures
  private typealias Rows = MentionsLayoutTests

  private let mine = Fix.event(
    Rows.me, 10, tags: [["imeta", "url https://media.example.com/a.jpg", "dim 1200x1200"]],
    content: "my post https://media.example.com/a.jpg")
  private let first: Event
  private let row: TimelineRowID

  init() {
    first = Rows.activity(1_000, kind: 7, of: mine, "+")
    row = HomeTimelineSource.rowID(first.id)
  }

  /// The row of one reaction, whose card has a picture, and replies below it.
  private func list() -> HomeTimelineSource {
    let replies = (0..<20).map { index in
      Fix.event(Rows.alice, 900 - Int64(index), tags: [["p", Rows.me.hex]], content: "a reply\nnumber \(index)")
    }
    let source = HomeTimelineSource(mentionsOf: Rows.me, host: .display())
    source.start([first] + replies, context: [mine], cut: false)
    return source
  }

  /// Nothing on the screen moves, at the top of the list and with the row's people under the bar: the row keeps the lines
  /// it has until it is off the screen, where it takes the other form, as it does at a pull.
  @Test(arguments: [0, 100] as [CGFloat]) func aRowOnTheScreenKeepsItsLines(scrolled: CGFloat) throws {
    let source = list()
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    let alone = try #require(sim.measuredHeights()[row])
    sim.beginSetup("scroll")
    sim.step(scroll: scrolled)
    sim.idle(2)
    let before = sim.visibleRows()
    try #require(before.first?.rowID == row && before.count > 1)

    sim.begin("somebody joins", moving: false)
    let second = Rows.activity(2_000, kind: 7, of: mine, "🔥", by: Fix.key(3))
    source.receive([second], context: [])
    sim.idle(3)
    #expect(drawn(source)?.crowd?.count == 2)
    #expect(sim.visibleRows() == before)

    /// Scrolls the row away, sees that nothing on the screen moves for it, and comes back.
    func leavesTheScreen(_ expected: (CGFloat) -> Bool) throws {
      sim.begin("off the screen", moving: true)
      sim.step(scroll: 600)
      sim.idle(2)
      let height = try #require(sim.measuredHeights()[row])
      #expect(expected(height), "\(height) pt, \(alone) pt for one person")
      sim.step(scroll: (sim.offset(of: row) ?? 0) + scrolled)
      sim.idle(2)
    }
    try leavesTheScreen { $0 > alone + 15 }

    sim.begin("a reaction is taken back", moving: false)
    let several = sim.visibleRows()
    source.receive([Fix.deletion(second.pubkey, 2_100, of: [second.id])], context: [])
    sim.idle(3)
    #expect(drawn(source)?.crowd?.count == 1)
    #expect(sim.visibleRows() == several)
    try leavesTheScreen { $0 == alone }
    #expect(sim.violations.isEmpty, "\(sim.violations)")
  }

  /// A pull asks for all that waits: the lines of the row on the screen and a late reply below it. Neither comes under the
  /// finger, but once the list stands still after the lift, and the row stays where the pull left it.
  @Test func aPullBringsWhatWaitsOnceTheListStandsStill() throws {
    let source = list()
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    let late = Fix.event(Fix.key(3), 950, tags: [["p", Rows.me.hex]], content: "a late reply")
    source.receive([Rows.activity(2_000, kind: 7, of: mine, "🔥", by: Fix.key(3)), late], context: [])
    sim.idle(3)
    let rows = source.rowIDs
    let height = try #require(sim.measuredHeights()[row])
    try #require(drawn(source)?.crowd?.count == 2 && source.waitingLateCount == 2)

    sim.begin("pull", moving: true)
    sim.pull()
    sim.bounceToTop()
    #expect(source.rowIDs == rows && sim.measuredHeights()[row] == height, "changed under the finger: \(sim.state())")
    sim.step()
    sim.step()
    #expect(source.rowIDs.prefix(2) == [row, HomeTimelineSource.rowID(late.id)])
    #expect((sim.measuredHeights()[row] ?? 0) > height + 15)
    try #require(sim.band == 0, "the refresh did not end")
    sim.closeRefreshBand()
    sim.idle(5)
    let offset = try #require(sim.offset(of: row))
    #expect(abs(offset) <= ContainerSimulation.threshold, "not back at the top: \(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations)")
  }

  /// Whoever joins the first row while only the foot of its card shows was not seen: people and sentence are at its top.
  @Test func whoJoinsOutOfSightWasNotSeen() throws {
    let source = list()
    var newest: [Int64?] = []
    source.profile?.actions = { if case .showsNewest(let order) = $0 { newest.append(order?.createdAt) } }
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    let height = try #require(sim.measuredHeights()[row])
    sim.step(scroll: height - 40)
    sim.idle(2)
    try #require(sim.visibleRows().first?.rowID == row)
    source.receive([Rows.activity(2_000, kind: 7, of: mine, "🔥", by: Fix.key(3))], context: [])
    sim.idle(3)
    #expect(!newest.contains(2_000))
    sim.step(scroll: sim.offset(of: row) ?? 0)
    sim.idle(2)
    #expect(newest.last == 2_000)
  }

  private func drawn(_ source: HomeTimelineSource) -> HomePost? {
    guard case .post(let post) = source.row(row)?.content else { return nil }
    return post
  }
}
