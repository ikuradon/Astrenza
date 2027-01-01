import CoreGraphics
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// The note of a quote among the words of its post comes late, in the real list (docs/spec.md, "Late content").
@MainActor @Suite(.serialized)
struct HomeQuotePlaceSimulationTests {
  private typealias Fix = HomeFixtures

  private let quoted = Fix.event(
    Fix.key(9), 10, content: (1...6).map { "line \($0) of the quoted note" }.joined(separator: "\n"))

  /// A post with four lines before its quote and four after it, between short ones.
  private func list() throws -> (source: HomeTimelineSource, row: TimelineRowID) {
    let address = try NostrURI.uri(for: .note(quoted.id))
    let words = (1...4).map { "words \($0)" }.joined(separator: "\n")
    let quoting = Fix.event(Fix.key(1), 1_000, content: "\(words)\n\(address)\n\(words)")
    let others = (0..<20).map { Fix.event(Fix.key(1), 990 - Int64($0) * 10, content: "a short post \($0)") }
    let source = HomeTimelineSource(authors: [Fix.key(1)], host: .display())
    source.start([quoting] + others, cut: false)
    return (source, HomeTimelineSource.rowID(quoting.id))
  }

  /// With the top of the row above the screen the words under the card are being read: they stay where they are, and the
  /// card grows once its row is off the screen, where nobody sees it either.
  @Test func aNoteThatComesWhileTheWordsAreReadLeavesThemWhereTheyAre() throws {
    let (source, row) = try list()
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    let small = try #require(sim.measuredHeights()[row])
    sim.beginSetup("scroll")
    // The last lines of the post and the rows below it.
    sim.step(scroll: small - 100)
    sim.idle(2)
    let before = sim.visibleRows()
    try #require(before.first?.rowID == row && before.count > 1)

    sim.begin("the quoted note comes", moving: false)
    source.receive([quoted], context: [])
    sim.idle(3)
    #expect(sim.visibleRows() == before)
    #expect(source.waitingLateCount == 0)

    sim.begin("off the screen", moving: true)
    sim.step(scroll: 400)
    sim.idle(2)
    #expect((sim.measuredHeights()[row] ?? 0) > small + 50)
    #expect(sim.violations.isEmpty, "\(sim.violations)")
  }

  /// With the top of the row on the screen it grows at once, below its top.
  @Test func aNoteThatComesUnderTheTopOfItsRowGrowsAtOnce() throws {
    let (source, row) = try list()
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    let small = try #require(sim.measuredHeights()[row])
    let top = try #require(sim.offset(of: row))
    sim.begin("the quoted note comes", moving: false)
    source.receive([quoted], context: [])
    sim.idle(3)
    #expect((sim.measuredHeights()[row] ?? 0) > small + 50)
    #expect(sim.offset(of: row) == top)
    #expect(sim.violations.isEmpty, "\(sim.violations)")
  }
}
