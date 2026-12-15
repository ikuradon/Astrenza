import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// Every frame is judged, under the workloads' checks too. A batch that takes the pinned row out of view is judged at
/// the row's layout position; a scroll that takes it out of view hands the pin to the row the list anchors to (R6 of the
/// layout the batch meets), judged in the same frame.
@MainActor
@Suite(.serialized)
struct PinOutOfViewTests {
  typealias Fix = HomeFixtures
  static let author = Fix.key(1)
  static let bio = (0..<30).map { "Line \($0) of a bio that goes on and on and wraps on a phone, and on" }
    .joined(separator: "\n")

  /// A profile list whose header shows its whole bio is pinned with a little less than half of it above the ruler (R6:
  /// more than half of it is visible). Closing the bio in a drag frame without scroll shrinks the header to less than
  /// the part above the ruler, so the header leaves the screen while it keeps its top. The container keeps it there and the
  /// check measures it there, not as a row the scroll took away; a 40 pt shift of the content after the batch moves the
  /// header and fails the check.
  @Test(arguments: [false, true])
  func aBatchThatShrinksThePinOutOfViewIsJudged(shifted: Bool) throws {
    let source = HomeTimelineSource(profile: ProfileHeader(author: Self.author), tab: .replies)
    source.start((0..<30).map { Fix.event(Self.author, 1_000 - 10 * Int64($0)) }, cut: false)
    let profile = try JSONSerialization.data(withJSONObject: ["about": Self.bio], options: .sortedKeys)
    source.receive([Fix.event(Self.author, 50, kind: 0, content: String(bytes: profile, encoding: .utf8) ?? "")])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.checkAsAWorkload()
    let header = ProfileListState.headerRowID
    sim.beginSetup("open the bio")
    sim.idle(2)
    sim.step { source.setBioOpen(true) }
    sim.idle(2)
    let open = try #require(sim.controller.indexByID[header].map { sim.controller.layout.heights[$0] })
    // R6 keeps a row more than half of which is visible: 20 pt short of half the open header above the ruler.
    let above = (open / 2 - 20).rounded()
    for _ in 0..<10 {
      guard let offset = sim.offset(of: header), abs(offset + above) > 0.001 else { break }
      sim.step(scroll: offset + above)
    }
    sim.idle(2)
    if shifted {
      _ = source.addApplyObserver { [weak sim] batch in
        guard let sim, batch.heightChanges.keys.contains(header) else { return }
        sim.collectionView.contentOffset.y += 40
      }
    }
    sim.momentum.isTracking = true
    sim.begin("close the bio", moving: true)
    #expect(sim.pinnedRow == header, "\(sim.state())")
    let unjudged = sim.unjudgedFrames
    sim.step { source.setBioOpen(false) }
    let closed = try #require(sim.controller.indexByID[header].map { sim.controller.layout.heights[$0] })
    #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(header) }, "\(sim.state())")
    #expect(closed < above, "the header is \(open) pt open and \(closed) pt closed, \(above) pt above the ruler")
    #expect(!sim.visibleRows().contains { $0.rowID == header }, "the header is still on screen: \(sim.state())")
    #expect(sim.unjudgedFrames == unjudged, "the frame went unjudged: \(sim.state())")
    #expect(sim.judgedRow == header, "\(sim.state())")
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix(header.rawValue) },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: header).map { abs($0 + above) < 1e-6 } == true, "\(sim.state())")
    }
  }

  /// A sub-point drift does not hide a batch's shift as the scroll takes the pin away (seed 1, no resolves, workload
  /// checks): e00100 pinned at the ruler drifts 2/3 pt down, within the 1 pt threshold; the next frame scrolls 1/3 pt
  /// more than its height, so the scroll alone would take it out of view at its expected top, but 1/3 pt of it still
  /// shows when the batch growing the row three below it applies. The container keeps R6's pick (the next row) and the
  /// sliver stays; a 40 pt shift of the content after that batch takes the sliver out of view and fails the check.
  @Test(arguments: [false, true])
  func aDriftedPinThatABatchShiftsAsTheScrollTakesItAwayIsJudged(shifted: Bool) throws {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    sim.checkAsAWorkload()
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    let grown = sim.controller.ids[index + 3]
    if shifted {
      _ = store.addApplyObserver { [weak sim] batch in
        guard let sim, batch.heightChanges.keys.contains(grown) else { return }
        sim.collectionView.contentOffset.y += 40
      }
    }
    sim.begin("scroll the drifted pin away with a batch", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    sim.step { sim.collectionView.contentOffset.y -= 2.0 / 3 }
    #expect(sim.offset(of: pinned).map { abs($0 - 2.0 / 3) < 1e-6 } == true, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    let height = sim.controller.layout.heights[index]
    sim.step(scroll: height + 1.0 / 3) { store.enqueue(.growth(grown, points: 20)) }
    #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(grown) }, "\(sim.state())")
    #expect(sim.judgedRow == pinned, "\(sim.state())")
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix(pinned.rawValue) },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.visibleRows().contains { $0.rowID == pinned }, "the sliver is gone: \(sim.state())")
      #expect(sim.topAnchor()?.frame.rowID == sim.controller.ids[index + 1], "\(sim.state())")
    }
  }

  enum ScrollAway: String, CaseIterable, CustomTestStringConvertible {
    case healthy, uncompensated, shifted
    var testDescription: String { rawValue }
  }

  /// A frame whose scroll takes the pinned row out of view hands the pin to R6's pick of the layout the batch meets and
  /// judges that row (seed 1, no resolves, workload checks: e00100 pinned at the ruler is scrolled 20 pt past its height
  /// while the row above it grows by 20 pt). The container keeps the next row 20 pt above the ruler; compensating
  /// nothing, or a 40 pt shift of the content after the batch, moves that row and fails the check.
  @Test(arguments: ScrollAway.allCases)
  func aScrollThatTakesThePinAwayHandsItToTheRowTheListAnchors(_ variant: ScrollAway) throws {
    let sim = ContainerSimulation(seed: 1, mutant: variant == .uncompensated ? .uncompensated : nil)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    sim.checkAsAWorkload()
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    let grown = sim.controller.ids[index - 1]
    let next = sim.controller.ids[index + 1]
    if variant == .shifted {
      _ = store.addApplyObserver { [weak sim] batch in
        guard let sim, batch.heightChanges.keys.contains(grown) else { return }
        sim.collectionView.contentOffset.y += 40
      }
    }
    sim.begin("scroll the pin away with a batch", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let unjudged = sim.unjudgedFrames
    sim.step(scroll: sim.controller.layout.heights[index] + 20) { store.enqueue(.growth(grown, points: 20)) }
    #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(grown) }, "\(sim.state())")
    #expect(!sim.visibleRows().contains { $0.rowID == pinned }, "e00100 still on screen: \(sim.state())")
    #expect(sim.unjudgedFrames == unjudged, "the frame went unjudged: \(sim.state())")
    #expect(sim.judgedRow == next, "\(sim.state())")
    if variant == .healthy {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: next).map { abs($0 + 20) < 1e-6 } == true, "\(sim.state())")
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(next.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    }
  }

  enum ScrollStepFault: String, CaseIterable, CustomTestStringConvertible {
    /// 600 pt, no batch: the scroll takes the pin out of view.
    case jump
    /// 600 pt, with a batch growing a row below the one the list anchors to after the scroll.
    case jumpWithGrowthBelow
    /// 105 pt, while a batch grows the pinned row: it stays on screen, less than half of it below the ruler.
    case jumpWhileThePinGrows
    var testDescription: String { rawValue }
    var points: CGFloat { self == .jumpWhileThePinGrows ? 105 : 600 }
  }

  /// A row that takes the pin over in a frame (from a scroll that takes the pin out of view, or a batch growing it) is
  /// judged against where it was before the frame's scroll, not where the scroll step left it (seed 1, no resolves,
  /// workload checks, e00100 pinned at the ruler). Scrolling the fault's distance in one drag frame hands the pin over
  /// and passes; scrolling 1 pt while the container's scroll handling moves the content the rest of the way puts the
  /// same rows in the same places, and fails the check on the row taking over.
  @Test(arguments: ScrollStepFault.allCases, [false, true])
  func aRowTakingThePinOverIsJudgedAgainstItsPlaceBeforeTheScroll(_ fault: ScrollStepFault, faulted: Bool) throws {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    sim.checkAsAWorkload()
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    var grown: TimelineRowID?
    switch fault {
    case .jump: break
    case .jumpWithGrowthBelow:
      let below = try #require(sim.controller.ids[index...].first { (sim.offset(of: $0) ?? 0) > fault.points + 100 })
      grown = below
    case .jumpWhileThePinGrows: grown = pinned
    }
    sim.begin("a row takes the pin over", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let handoffs = sim.scrollHandoffs
    let unjudged = sim.unjudgedFrames
    let scroll = faulted ? 1 : fault.points + 1
    sim.step(
      scroll: scroll, before: { if let grown { store.enqueue(.growth(grown, points: 20)) } },
      scrollFault: { if faulted { sim.collectionView.contentOffset.y += fault.points } })
    if let grown { #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(grown) }, "\(sim.state())") }
    #expect(sim.unjudgedFrames == unjudged, "the frame went unjudged: \(sim.state())")
    let judged = try #require(sim.judgedRow)
    let judgedIndex = try #require(sim.controller.indexByID[judged])
    #expect(judgedIndex > index, "\(sim.state())")
    if let grown, grown != pinned {
      #expect(try #require(sim.controller.indexByID[grown]) > judgedIndex, "\(sim.state())")
    }
    if fault == .jumpWhileThePinGrows {
      #expect(sim.scrollHandoffs == handoffs, "the scroll handed the pin over: \(sim.state())")
      #expect(sim.visibleRows().contains { $0.rowID == pinned }, "the pin left the screen: \(sim.state())")
    } else {
      #expect(sim.scrollHandoffs == handoffs + 1, "\(sim.state())")
    }
    if faulted {
      #expect(
        sim.violations.contains {
          $0.kind == .anchorMoved && $0.detail.hasPrefix("\(judged.rawValue) off by -\(Int(fault.points)).")
        }, "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A scroll that hands the pin to a gap row whose load fills it in the same frame (a home list of 35 newer and 25
  /// older posts, scrolled in one drag frame from the top until the gap row sits 10 pt below the ruler, while the load
  /// brings two posts of the gap and a new top post arrives). The post above the gap was only estimated before the
  /// frame; the scroll measures it, and the container keeps it where that measured layout has it. The check expects it
  /// there too; a shift of the content after the batch by the estimate's error, which puts the post where its estimated
  /// height would, fails the check.
  @Test(arguments: [false, true])
  func aScrollToAGapItsFrameFillsJudgesThePostAboveAtItsMeasuredHeight(shifted: Bool) throws {
    let alice = Fix.key(1)
    let bob = Fix.key(2)
    let source = HomeTimelineSource(authors: [alice, bob])
    source.gapLoadRequested = { _, _ in }
    source.showGaps([2_001...2_650])
    let newer = (0..<35).map { Fix.event(alice, 3_000 - 10 * Int64($0)) }
    source.start(newer + (0..<25).map { Fix.event(alice, 2_000 - 10 * Int64($0)) }, cut: false)
    source.tick(now: 1)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let gap = HomeGap.rowID(lowerBound: 2_001)
    sim.beginSetup("load the gap")
    source.loadGap(gap)
    sim.idle(2)
    let index = try #require(source.index(of: gap))
    let above = source.rowIDs[index - 1]
    let cache = try #require(sim.controller.heightCache)
    #expect(!cache.isMeasured(above), "the post above the gap is measured before the scroll")
    if shifted {
      _ = source.addApplyObserver { [weak sim] batch in
        guard let sim, batch.filledGaps.contains(gap), let cache = sim.controller.heightCache else { return }
        sim.collectionView.contentOffset.y += cache.estimate - cache.height(above)
      }
    }
    sim.momentum.isTracking = true
    sim.begin("scroll to the gap as it fills", moving: true)
    let scroll = try #require(sim.offset(of: gap)) - 10
    sim.step(scroll: scroll, userAction: true) {
      source.receive([Fix.event(bob, 3_200), Fix.event(bob, 2_500), Fix.event(bob, 2_400)])
      source.showWaitingChanges()
    }
    #expect(
      sim.frameBatches.contains { $0.filledGaps.contains(gap) && !$0.insertedIDs.isEmpty }, "\(sim.state())")
    #expect(abs(cache.estimate - cache.height(above)) > 1, "the post above the gap measured at its estimate")
    #expect(sim.judgedRow == above, "\(sim.state())")
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix(above.rawValue) },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }
}
