import HomeTimeline
import NostrKit
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Mutes on the screen (docs/spec.md, "Mutes"): the heights of what a mute draws, measured on the real row, and TL-1
/// while a new mute dims rows and a pull takes them away.
@MainActor @Suite(.serialized)
struct HomeMuteLayoutTests {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let bob = Fix.key(2)

  static func rules() -> MuteRules {
    MuteRules([MuteItem(kind: .person, value: bob.hex)], account: nil, at: 0, version: 1)
  }

  /// The row of `event`, its card's note stored or not, as `rules` judge both.
  private func row(
    _ event: Event, card: Event? = nil, rules: MuteRules = .none, collapses: Bool = false
  ) throws -> HomePost {
    let context = card.map { [$0] } ?? []
    var home = HomeMaterializer(authors: [Self.alice, Self.bob])
    home.collapsesMuted = collapses
    _ = home.start([event], context: context, cut: false, muted: rules.muted(among: [event] + context))
    return try #require(home.post(event.id))
  }

  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func aMuteDrawsAtTheHeightThatWasThere(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    func height(_ post: HomePost) -> CGFloat { HomeResolverLayoutTests.height(post, width: width, size: size) }
    let note = Fix.event(Self.bob, 10, content: "the note\nwith\nlines")
    let quote = Fix.event(Self.alice, 100, tags: [["q", note.id.hex]], content: "quoting")
    let repost = Fix.event(Self.alice, 100, kind: 6, tags: [["e", note.id.hex], ["p", Self.bob.hex]])

    // A muted note's card is as high as while it loads.
    #expect(try height(row(quote, card: note, rules: Self.rules())) == height(row(quote)))
    var muted = try row(repost)
    muted.card?.state = .muted
    #expect(try height(muted) == height(row(repost)))

    // What showed before the mute keeps its height.
    let drawn = try row(quote, card: note)
    var dimmed = drawn
    dimmed.card?.isDimmed = true
    #expect(height(dimmed) == height(drawn))
    dimmed = drawn
    dimmed.mute = .dimmed
    #expect(height(dimmed) == height(drawn))

    // A collapsed post has one height, whatever it holds.
    let posts = [note, Fix.event(Self.bob, 20), Fix.event(Self.bob, 30, tags: [["content-warning", ""]])]
    let collapsed = try posts.map { try row($0, rules: Self.rules(), collapses: true) }
    #expect(collapsed.allSatisfy { $0.mute == .collapsed })
    #expect(Set(collapsed.map(height)).count == 1)
  }

  /// Muted posts are on screen, above the post being read and below it.
  @Test func aMuteAndThePullAfterItMoveNoPostBeingRead() async throws {
    let events = (0..<40).map { Fix.event($0 % 3 == 1 ? Self.bob : Self.alice, 1_000 - Int64($0)) }
    let source = HomeTimelineSource(authors: [Self.alice, Self.bob])
    source.mutes.judge = { request in
      HomeMuteAnswer(muted: request.rules.muted(among: events), judged: Set(events.map(\.id)))
    }
    source.start(events, cut: false)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    let bobs = Set(events.filter { $0.pubkey == Self.bob }.map { HomeTimelineSource.rowID($0.id) })
    // Down to a post of Alice's with muted ones above and below it.
    sim.beginSetup("scroll")
    for _ in 0..<10 { sim.step(scroll: 60) }
    while let row = source.readingAnchor?.rowID, bobs.contains(row) { sim.step(scroll: 20) }
    sim.idle(2)
    let reading = try #require(source.readingAnchor?.rowID)
    let before = sim.visibleRows().map { ($0.rowID, sim.offset(of: $0.rowID)) }
    try #require(before.contains { bobs.contains($0.0) })

    sim.begin("mute", moving: false)
    source.setMutes(Self.rules())
    await source.mutes.judging?.value
    sim.idle(3)
    #expect(source.post(before.first { bobs.contains($0.0) }?.0 ?? reading)?.mute == .dimmed)
    for (row, offset) in before { #expect(sim.offset(of: row) == offset, "the mute moved \(row.rawValue)") }

    let offset = try #require(sim.offset(of: reading))
    source.refresh()
    sim.idle(3)
    #expect(source.rowIDs.allSatisfy { !bobs.contains($0) })
    let moved = try #require(sim.offset(of: reading)) - offset
    #expect(abs(moved) <= ContainerSimulation.threshold, "the post being read moved \(moved) pt")
  }
}
