import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// A batch that takes the pinned row out of view, with no scroll, is no scroll that took it there: the check judges the
/// row at its layout position (under the workloads' checks too, which expect frames the scroll alone takes the pin out
/// of view to go unjudged).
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
}
