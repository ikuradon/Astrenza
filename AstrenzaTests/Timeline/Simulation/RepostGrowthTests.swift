import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A repost's row as the post being read (decision 0002, "Reposts"): its target arriving or going is a declared height
/// change of that row, below its strip and its target's avatar and name line, and the row's top stays where it is.
/// Near the end of a list a shrink gets its end space ("End of a list"); a target taller than the screen keeps the row
/// the reading position.
extension EndSpaceTests {
  var carol: PublicKey { Fix.key(3) }

  /// A note by an author the list does not show, and a repost of it by `alice` at `second`.
  func reposted(_ content: String, at second: Int64) -> (target: Event, repost: Event) {
    let target = Fix.event(carol, 50, content: content)
    let repost = Fix.event(alice, second, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]])
    return (target, repost)
  }

  /// A list of `shape` over `events`, the target given as stored context when `context` holds it.
  func repostSource(
    _ shape: ClosingList, events: [Event], context: [Event], mutant: HomeTimelineMutant? = nil
  ) -> HomeTimelineSource {
    let source: HomeTimelineSource
    switch shape {
    case .closedHome:
      source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
      source.start(events, context: context, cut: true)
    case .profile:
      source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies, mutant: mutant)
      source.start(events, context: context, cut: false)
    }
    source.tick(now: 1)
    return source
  }

  /// The repost of a tall note is read at the end of the list (a closed home window, a profile list), and the note's
  /// author deletes it: the row goes back to the placeholder, a declared shrink of several hundred points. Its top stays,
  /// a post stays on screen, and the shortfall is end space in the same update. The `endShrinkClamped` mutant adds no
  /// end space: the row moves down.
  @Test(arguments: ClosingList.allCases, [nil, CollectionTimelineMutant.endShrinkClamped])
  func aRepostReadAtTheEndWhoseTargetIsDeletedKeepsItsPlace(
    shape: ClosingList, mutant: CollectionTimelineMutant?
  ) throws {
    let (target, repost) = reposted(Self.tallText, at: 390)
    let row = HomeTimelineSource.rowID(repost.id)
    var tried: [String] = []
    for count in 1...14 {
      let below = (0..<count).map { Fix.event(alice, 380 - 10 * Int64($0)) }
      let source = repostSource(shape, events: middle + [Fix.event(alice, 400), repost] + below, context: [target])
      let sim = ContainerSimulation(home: source, mutant: mutant)
      defer { sim.tearDown() }
      Self.toEnd(sim)
      guard let anchor = sim.controller.currentReference(), anchor.id == row else {
        tried.append("\(count): \(sim.controller.currentReference()?.id.rawValue.prefix(8) ?? "none")")
        continue
      }
      let before = try #require(Self.height(row, in: sim))
      sim.begin("target deleted", moving: false)
      sim.step { source.receive([Fix.deletion(carol, 3_100, of: [target.id])]) }
      sim.idle(3)
      let after = try #require(Self.height(row, in: sim))
      #expect(before - after > 200, "the row did not shrink: \(before) -> \(after)")
      guard case .post(let shown)? = source.row(row)?.content else {
        Issue.record("the repost's row is gone")
        return
      }
      #expect(HomeTimelineSource.layout(of: shown).repost == .placeholder)
      #expect(sim.anchorRemovals == 0, "a shrink removed the anchored row")
      Self.expectKept(anchor, in: sim, mutant: mutant)
      if mutant == nil {
        #expect(sim.visibleRows().contains { $0.rowID == row }, "\(sim.state())")
        #expect(!sim.violations.contains { $0.kind == .anchorLost })
      }
      return
    }
    Issue.record("no list makes the repost the post being read at the end: \(tried)")
  }

  /// The moment a reposted note arrives while its repost's row is the post being read, a little above the ruler.
  enum RepostArrival: String, CaseIterable, Sendable {
    /// The list rests.
    case atRest
    /// A finger on the list: it applies at once.
    case dragging
    /// The list decelerates: it waits for the momentum's end.
    case coasting
  }

  /// A note taller than the screen arrives while its repost's row is the post being read, 20 pt above the ruler with
  /// posts above and below it: the placeholder becomes the full note, the row grows past the screen's height, and its
  /// top stays (resting, dragged, or at the end of a momentum that held it). The `wrongPick` mutant compensates against
  /// a row below: the repost's row moves by its own growth.
  @Test(arguments: RepostArrival.allCases, [nil, CollectionTimelineMutant.wrongPick])
  func aTallTargetArrivingOnTheRepostBeingReadKeepsItsTop(
    arrival: RepostArrival, mutant: CollectionTimelineMutant?
  ) throws {
    // Twelve lines, a picture at the box's cap, a link card with its picture (the page was read for a post above) and
    // a quote card: taller than the screen.
    let page = "https://example.com/a-page"
    let quoted = Fix.event(bob, 40)
    let target = Fix.event(carol, 50, tags: [["q", quoted.id.hex]], content: Self.tallText + " " + page)
    let repost = Fix.event(alice, 2_905, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]])
    let row = HomeTimelineSource.rowID(repost.id)
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(middle + [Fix.event(bob, 2_955, content: page), repost], cut: false)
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
    sim.begin("target arrives", moving: arrival != .atRest)
    sim.momentum.isTracking = arrival == .dragging
    sim.momentum.isDecelerating = arrival == .coasting
    sim.step { source.receive([target]) }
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
    #expect(after > sim.viewport.height, "the row is not taller than the screen: \(after), \(sim.viewport.height)")
    guard mutant == nil else {
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      return
    }
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: row) ?? .nan) + 20) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.controller.currentReference()?.id == row, "\(sim.state())")
  }
}
