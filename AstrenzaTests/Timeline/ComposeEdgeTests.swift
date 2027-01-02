import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The fan of the button for a new post from the right edge of a list (docs/spec.md, "The compose button"; decision 0008):
/// the strip is its own only while the switch is on.
@MainActor @Suite(.hangCap)
struct ComposeEdgeTests {
  private let left = CGPoint(x: -400, y: 20)
  private let up = CGPoint(x: -100, y: -400)
  private let edge = CGPoint(x: 390, y: 640)

  /// Off, as it is at first: the row is swiped from there too, and the fan stays closed.
  @Test func withoutTheSwitchTheStripIsLikeAnyOtherPlace() async throws {
    try await onAList { writer, swipe, pan in
      for start in [edge, CGPoint(x: 300, y: 640)] { swipes(from: start, writer, swipe, pan) }
    }
  }

  @Test func withTheSwitchTheStripIsTheFans() async throws {
    try await onAList { writer, swipe, pan in
      AppPreferences.shared.composesFromEdge = true
      #expect(pan.begins(at: edge, speed: left, swipe))
      pan.moves(.began, to: CGPoint(x: edge.x - 12, y: edge.y), swipe)
      let arc = try #require(writer.fan.opened?.arc)
      #expect(arc.middle.y == edge.y && !pan.movedRow(by: -60, swipe))
      pan.moves(.changed, to: arc.places[0], swipe)
      pan.moves(.ended, to: arc.places[0], swipe)
      #expect(writer.composing == ComposerRequest(place: .newPost, source: .photos) && writer.fan.opened == nil)
      // What goes up or down scrolls, and what goes out over the edge is nothing.
      #expect(!pan.begins(at: edge, speed: up, swipe) && !pan.begins(at: edge, speed: CGPoint(x: 400, y: 0), swipe))
      // Something takes the finger away.
      #expect(pan.begins(at: edge, speed: left, swipe))
      pan.moves(.began, to: edge, swipe)
      pan.moves(.cancelled, to: edge, swipe)
      #expect(writer.fan.opened == nil)
      // Farther in, and in the upper half, the rows are swiped as before.
      for start in [CGPoint(x: 370, y: 640), CGPoint(x: 390, y: 300)] { swipes(from: start, writer, swipe, pan) }
      // An account that cannot write has no fan.
      writer.signing = nil
      swipes(from: edge, writer, swipe, pan)
    }
  }

  /// A movement to the left takes the row along, and one upwards is the list's.
  private func swipes(from start: CGPoint, _ writer: AccountWriter, _ swipe: TimelineSwipe, _ pan: ScriptedPan) {
    #expect(!pan.begins(at: start, speed: up, swipe) && pan.begins(at: start, speed: left, swipe))
    pan.moves(.began, to: CGPoint(x: start.x - 12, y: start.y), swipe)
    #expect(writer.fan.opened == nil && pan.movedRow(by: -60, swipe))
    pan.moves(.cancelled, to: start, swipe)
  }

  private func onAList(_ work: (AccountWriter, TimelineSwipe, ScriptedPan) throws -> Void) async throws {
    let writer = try await ComposerModelTests().writer()
    // From here on nothing waits: the preferences are those of the whole app.
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    let author = HomeFixtures.key(1)
    let home = HomeTimelineSource(authors: [author])
    home.start((0..<30).map { HomeFixtures.event(author, 1_000 - Int64($0), content: "a post") }, cut: true)
    let list = ContainerSimulation(home: home)
    defer { list.tearDown() }
    list.controller.writer = writer
    writer.fan.page = list.window.bounds
    try work(writer, try #require(list.controller.swipe), ScriptedPan(list: list.collectionView))
  }
}

/// A finger that is where the test says.
@MainActor
private final class ScriptedPan: UIPanGestureRecognizer {
  private let list: UICollectionView
  private var start = CGPoint.zero
  private var finger = CGPoint.zero
  private var speed = CGPoint.zero
  private var phase = UIGestureRecognizer.State.possible

  init(list: UICollectionView) {
    self.list = list
    super.init(target: nil, action: nil)
  }

  /// What the swipe answers when UIKit asks whether it begins.
  func begins(at point: CGPoint, speed: CGPoint, _ swipe: TimelineSwipe) -> Bool {
    // As far as it has to go before UIKit asks.
    (start, self.speed, phase) = (point, speed, .possible)
    let length = max(hypot(speed.x, speed.y), 1)
    finger = CGPoint(x: point.x + 10 * speed.x / length, y: point.y + 10 * speed.y / length)
    return swipe.gestureRecognizerShouldBegin(self)
  }

  func moves(_ phase: UIGestureRecognizer.State, to point: CGPoint, _ swipe: TimelineSwipe) {
    (self.phase, finger) = (phase, point)
    swipe.moved(self)
  }

  /// Whether a row follows the finger.
  func movedRow(by way: CGFloat, _ swipe: TimelineSwipe) -> Bool {
    moves(.changed, to: CGPoint(x: start.x + way, y: start.y), swipe)
    return list.visibleCells.contains { $0.contentView.layer.sublayerTransform.m41 == way }
  }

  override var view: UIView? { list }
  override var state: UIGestureRecognizer.State {
    get { phase }
    set { phase = newValue }
  }
  override func location(in view: UIView?) -> CGPoint { view?.convert(finger, from: nil) ?? finger }
  override func translation(in view: UIView?) -> CGPoint { CGPoint(x: finger.x - start.x, y: finger.y - start.y) }
  override func velocity(in view: UIView?) -> CGPoint { speed }
}
