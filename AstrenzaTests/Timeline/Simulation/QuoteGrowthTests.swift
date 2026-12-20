import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A quote card in the row being read (decision 0002, "Quote cards"): its note arriving, going or revealed is a declared
/// height change of that row, below its name line, and the row's top stays where it is. Near the end of a list a
/// shrink gets its end space ("End of a list"); a row taller than the screen keeps the reading position.
extension EndSpaceTests {
  /// A quote by `alice` at `second` of `quoted`.
  func quoting(_ quoted: Event, at second: Int64) -> Event {
    Fix.event(alice, second, tags: [["q", quoted.id.hex]], content: "quoting a note")
  }

  /// A quote of a tall note (six lines and a picture at the box's cap) is read at the end of the list (a closed home
  /// window, a profile list), and the note's author deletes it: the card goes back to the small card, a declared shrink
  /// of a few hundred points. Its top stays, a post stays on screen, and the shortfall is end space in the same update.
  /// The `endShrinkClamped` mutant adds no end space: the row moves down.
  @Test(arguments: ClosingList.allCases, [nil, CollectionTimelineMutant.endShrinkClamped])
  func aQuoteReadAtTheEndWhoseNoteIsDeletedKeepsItsPlace(
    shape: ClosingList, mutant: CollectionTimelineMutant?
  ) throws {
    let quoted = Fix.event(carol, 50, content: Self.tallText)
    let quote = quoting(quoted, at: 390)
    let row = HomeTimelineSource.rowID(quote.id)
    var tried: [String] = []
    for count in 1...14 {
      let below = (0..<count).map { Fix.event(alice, 380 - 10 * Int64($0)) }
      let source = repostSource(shape, events: middle + [Fix.event(alice, 400), quote] + below, context: [quoted])
      let sim = ContainerSimulation(home: source, mutant: mutant)
      defer { sim.tearDown() }
      Self.toEnd(sim)
      guard let anchor = sim.controller.currentReference(), anchor.id == row else {
        tried.append("\(count): \(sim.controller.currentReference()?.id.rawValue.prefix(8) ?? "none")")
        continue
      }
      let before = try #require(Self.height(row, in: sim))
      sim.begin("note deleted", moving: false)
      sim.step { source.receive([Fix.deletion(carol, 3_100, of: [quoted.id])]) }
      sim.idle(3)
      let after = try #require(Self.height(row, in: sim))
      #expect(before - after > 200, "the row did not shrink: \(before) -> \(after)")
      guard case .post(let shown)? = source.row(row)?.content else {
        Issue.record("the quote's row is gone")
        return
      }
      #expect(HomeTimelineSource.layout(of: shown).quote == .small)
      #expect(sim.anchorRemovals == 0, "a shrink removed the anchored row")
      Self.expectKept(anchor, in: sim, mutant: mutant)
      if mutant == nil {
        #expect(sim.visibleRows().contains { $0.rowID == row }, "\(sim.state())")
        #expect(!sim.violations.contains { $0.kind == .anchorLost })
      }
      return
    }
    Issue.record("no list makes the quote the post being read at the end: \(tried)")
  }

  /// The tallest row: a repost of a note of twelve lines with a picture at the box's cap, a link card with its picture
  /// and a quote card, taller than the screen. The quoted note (six lines, a picture at the cap) arrives while the
  /// repost's row is the post being read, 20 pt above the ruler with posts above and below it: the small card becomes
  /// the note, the row grows, and its top stays (resting, dragged, or at the end of a momentum that held it). The
  /// `wrongPick` mutant compensates against a row below: the repost's row moves by its own growth.
  @Test(arguments: RepostArrival.allCases, [nil, CollectionTimelineMutant.wrongPick])
  func aQuotedNoteArrivingInTheTallestRowBeingReadKeepsItsTop(
    arrival: RepostArrival, mutant: CollectionTimelineMutant?
  ) throws {
    let page = "https://example.com/a-page"
    let quoted = Fix.event(Fix.key(5), 40, content: Self.tallText)
    let target = Fix.event(carol, 50, tags: [["q", quoted.id.hex]], content: Self.tallText + " " + page)
    let repost = Fix.event(alice, 2_905, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]])
    let row = HomeTimelineSource.rowID(repost.id)
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(middle + [Fix.event(bob, 2_955, content: page), repost], context: [target], cut: false)
    source.tick(now: 1)
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    sim.beginSetup("to the repost")
    let preview = LinkPreview(
      title: "A page", description: "What the page says", image: "https://example.com/og/a-page.png",
      imageSize: try Self.size(1_000, 1_000))
    sim.step { source.receive(resolved: [.preview(page, preview)]) }
    sim.idle(2)
    for _ in 0..<8 {
      guard let offset = sim.offset(of: row), abs(offset + 20) > 1e-9 else { break }
      sim.step(scroll: min(offset + 20, 400))
    }
    sim.idle(3)
    let anchor = try #require(sim.topAnchor())
    #expect(anchor.frame.rowID == row && abs(anchor.offset + 20) < 1e-9, "the repost is not read: \(sim.state())")
    let before = try #require(Self.height(row, in: sim))
    #expect(before > sim.viewport.height, "the row is not taller than the screen: \(before), \(sim.viewport.height)")
    sim.begin("quoted note arrives", moving: arrival != .atRest)
    sim.momentum.isTracking = arrival == .dragging
    sim.momentum.isDecelerating = arrival == .coasting
    sim.step { source.receive([quoted]) }
    sim.idle(3)
    if arrival == .coasting {
      #expect(Self.height(row, in: sim) == before, "the growth applied during the momentum")
      sim.momentum.isDecelerating = false
      sim.step()
      sim.idle(3)
    }
    sim.momentum.isTracking = false
    sim.idle(2)
    let after = try #require(Self.height(row, in: sim))
    #expect(after - before > 200, "the quote card did not grow: \(before) -> \(after)")
    guard mutant == nil else {
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      return
    }
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: row) ?? .nan) + 20) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.controller.currentReference()?.id == row, "\(sim.state())")
  }

  /// The reveal of a covered quoted note in the row being read, 20 pt above the ruler: the row grows below its name
  /// line and its top stays, at rest, during a drag, and when a momentum began before the reveal's tick (it waits for
  /// the momentum's end). The `wrongPick` mutant compensates against a row below: the row moves by its own growth.
  @Test(arguments: RepostArrival.allCases, [nil, CollectionTimelineMutant.wrongPick])
  func aRevealOnThePostBeingReadKeepsItsTop(arrival: RepostArrival, mutant: CollectionTimelineMutant?) throws {
    let quoted = Fix.event(carol, 50, tags: [["content-warning", "spoiler"]], content: Self.tallText)
    let quote = quoting(quoted, at: 2_905)
    let row = HomeTimelineSource.rowID(quote.id)
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(middle + [quote], context: [quoted], cut: false)
    source.tick(now: 1)
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    sim.beginSetup("to the quote")
    for _ in 0..<8 {
      guard let offset = sim.offset(of: row), abs(offset + 20) > 1e-9 else { break }
      sim.step(scroll: min(offset + 20, 400))
    }
    sim.idle(3)
    let anchor = try #require(sim.topAnchor())
    #expect(anchor.frame.rowID == row && abs(anchor.offset + 20) < 1e-9, "the quote is not read: \(sim.state())")
    let before = try #require(Self.height(row, in: sim))
    sim.begin("reveal", moving: arrival != .atRest)
    sim.momentum.isTracking = arrival == .dragging
    sim.momentum.isDecelerating = arrival == .coasting
    sim.step { source.perform(.revealQuote(quote.id)) }
    sim.idle(3)
    if arrival == .coasting {
      #expect(Self.height(row, in: sim) == before, "the reveal applied during the momentum")
      sim.momentum.isDecelerating = false
      sim.step()
      sim.idle(3)
    }
    sim.momentum.isTracking = false
    sim.idle(2)
    let after = try #require(Self.height(row, in: sim))
    #expect(after - before > 200, "the reveal did not grow the row: \(before) -> \(after)")
    guard mutant == nil else {
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      return
    }
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: row) ?? .nan) + 20) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.controller.currentReference()?.id == row, "\(sim.state())")
  }

  /// A reading position restored onto a quote whose note is not stored yet, with more than half of the row above the
  /// ruler (R6 alone would keep the row below it): the note arrives, a covered one is revealed, its picture learns it is
  /// wide, and its author deletes it, each a declared change of the restored row. Until the reader's first touch the
  /// restored row is the one kept: it stays at its saved offset through all of them. With `sharedNote`, a row above
  /// quotes the same note, so the same batches change it too.
  @Test(arguments: [false, true], [false, true])
  func aRestoredQuoteStaysAtItsSavedOffsetAsItsNoteArrivesAndGoes(covered: Bool, sharedNote: Bool) throws {
    let quoted = Fix.event(
      carol, 50, tags: covered ? [["content-warning", "spoiler"]] : [], content: Self.tallText)
    let quote = quoting(quoted, at: 2_905)
    let above = Fix.event(bob, 2_915, tags: [["q", quoted.id.hex]], content: "quoting it too")
    let events = middle + [quote] + (sharedNote ? [above] : [])
    let row = HomeTimelineSource.rowID(quote.id)
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(events, cut: false)
    let saved = try savedOffset(of: row, events: events)
    let position = HomeSavedPosition(post: quote.id, offset: Double(saved))
    source.restore(HomeRestore(saved: position, order: HomeOrder(createdAt: quote.createdAt, id: quote.id)))
    let sim = ContainerSimulation(home: source, listFirst: true)
    defer { sim.tearDown() }
    sim.begin("restored", pinning: row)
    expectRestored(row, at: saved, in: sim, source: source, quote: .small)
    let aboveRow = HomeTimelineSource.rowID(above.id)
    let aboveBefore = Self.height(aboveRow, in: sim)
    sim.begin("note arrives", moving: false)
    sim.step { source.receive([quoted]) }
    sim.idle(3)
    expectRestored(row, at: saved, in: sim, source: source, quote: covered ? .covered : nil)
    if sharedNote {
      #expect(Self.height(aboveRow, in: sim) != aboveBefore, "the other quote did not change: \(sim.state())")
    }
    if covered {
      sim.begin("reveal", moving: false)
      sim.step { source.perform(.revealQuote(quote.id)) }
      sim.idle(3)
      expectRestored(row, at: saved, in: sim, source: source, quote: nil)
    }
    sim.begin("picture size", moving: false)
    let size = try Self.size(3_000, 1_000)
    sim.step { source.receive(resolved: [.pictureSize(Self.tallPicture, size), .image(Self.tallPicture, .media)]) }
    sim.idle(3)
    expectRestored(row, at: saved, in: sim, source: source, quote: nil)
    sim.begin("note deleted", moving: false)
    sim.step { source.receive([Fix.deletion(carol, 3_100, of: [quoted.id])]) }
    sim.idle(3)
    expectRestored(row, at: saved, in: sim, source: source, quote: .small)
  }

  /// The offset to save for `row`: its top 70 % of its height above the ruler, in whole points, measured in a list of
  /// `events` with the quoted note not stored.
  private func savedOffset(of row: TimelineRowID, events: [Event]) throws -> CGFloat {
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(events, cut: false)
    source.tick(now: 1)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.beginSetup("to the quote")
    for _ in 0..<8 {
      guard let offset = sim.offset(of: row), abs(offset) > 1e-9 else { break }
      sim.step(scroll: min(offset, 400))
    }
    sim.idle(3)
    let height = try #require(Self.height(row, in: sim))
    return -(height * 0.7).rounded()
  }

  /// The restored row is the one the container keeps, at its saved offset, more than half of it above the ruler, with
  /// no violation; its quote card draws `quote` (`nil`: the note).
  private func expectRestored(
    _ row: TimelineRowID, at saved: CGFloat, in sim: ContainerSimulation, source: HomeTimelineSource,
    quote: HomeQuoteLayout?,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
    #expect(sim.controller.restoredReference?.id == row, "\(sim.state())", sourceLocation: sourceLocation)
    let offset = sim.offset(of: row) ?? .nan
    #expect(abs(offset - saved) <= ContainerSimulation.geometryNoise, "\(sim.state())", sourceLocation: sourceLocation)
    guard case .post(let shown)? = source.row(row)?.content else {
      Issue.record("the quote's row is gone", sourceLocation: sourceLocation)
      return
    }
    switch (quote, HomeTimelineSource.layout(of: shown).quote) {
    case (nil, .note): break
    case (let quote?, let layout): #expect(layout == quote, sourceLocation: sourceLocation)
    case (nil, let layout):
      Issue.record("the card does not draw the note: \(String(describing: layout))", sourceLocation: sourceLocation)
    }
  }
}
