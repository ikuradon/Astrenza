import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// What a finger that pulls a list does (docs/spec.md, "A pull"; `ListPull`). The finger is said to be there or not; how
/// far it drew the list is the list's offset, as UIKit sets it.
@MainActor
struct ListPullTests {
  @Test func liftedBeyondTheThresholdItAsksOnce() {
    let list = Pulled()
    list.draw(to: 100)
    #expect(list.asked == 0, "asked while the finger is down")
    list.lift()
    #expect(list.asked == 1 && list.pull.isRunning)
    #expect(list.open == 100 && list.view.contentInset.top == 20 + ListPull.band, "the lift moved the list")
    // Back to the space, where a finger pulls again: the refresh that runs is the one it gets.
    list.scroll(to: ListPull.band)
    list.draw(to: 190)
    list.lift()
    #expect(list.asked == 1)
    list.scroll(to: ListPull.band)
    list.pull.end()
    list.pull.goBack()
    #expect(list.open == ListPull.band && list.view.contentInset.top == 20, "the end moved the list")
    #expect(list.wentBack)
    list.scroll(to: 0)
    #expect(!list.pull.isRunning && !list.showsPlanet)
    list.draw(to: 100)
    list.lift()
    #expect(list.asked == 2, "the next pull asks nobody")
  }

  @Test(arguments: [[83], [100, 60], [100, 60, 0], [60, 0]])
  func pulledBackOrTooLittleItAsksNobody(ways: [Int]) {
    let list = Pulled()
    for way in ways { list.draw(to: CGFloat(way)) }
    list.lift()
    #expect(list.asked == 0 && !list.pull.isRunning && list.view.contentInset.top == 20)
    list.scroll(to: 0)
    #expect(!list.showsPlanet)
  }

  @Test func theFingerFeelsTheThresholdBothWays() {
    let list = Pulled()
    for way in [50, 90, 82, 120, 70, 30, 90, 0] { list.draw(to: CGFloat(way)) }
    #expect(list.felt == [.threshold, .back, .threshold, .back])
  }

  /// "Haptics" in the settings.
  @Test(arguments: Haptics.allCases)
  func theFingerFeelsNothingWithoutHaptics(haptics: Haptics) {
    let before = AppPreferences.shared
    defer { AppPreferences.shared = before }
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    AppPreferences.shared.haptics = haptics
    let (threshold, back) = (CountedTap(style: .medium), CountedTap(style: .light))
    let feedback = PullFeedback(threshold: threshold, back: back)
    feedback.prepare()
    feedback.play(.threshold)
    feedback.play(.back)
    let calls = haptics != .none ? ["prepare", "tap"] : []
    #expect(threshold.calls == calls && back.calls == calls)
  }

  /// A fling to the top bounces past it, and a tap on the status bar or the tab scrolls there.
  @Test func aListThatMovesByItselfIsNotPulled() {
    let list = Pulled()
    for way in [300, -200, 0, 40, 100, 30, 0] { list.scroll(to: CGFloat(way)) }
    list.lift()
    #expect(list.asked == 0 && list.felt.isEmpty && !list.showsPlanet)
  }

  /// A call, for example, takes the finger off the list: nobody lifted it.
  @Test func aFingerThatIsTakenAwayAsksNobody() {
    let list = Pulled()
    list.draw(to: 100)
    list.isTouched = false
    list.scroll(to: 40)
    list.scroll(to: 0)
    #expect(list.asked == 0 && !list.showsPlanet && list.view.contentInset.top == 20)
  }

  /// The refresh ended, and a finger catches the list on its way back.
  @Test func pulledAgainWhileTheSpaceClosesItAsksAnew() {
    let list = Pulled()
    list.draw(to: 100)
    list.lift()
    list.scroll(to: ListPull.band)
    list.pull.end()
    list.pull.goBack()
    list.scroll(to: 50)
    list.draw(to: 100)
    list.lift()
    #expect(list.asked == 2 && list.pull.isRunning && list.felt == [.threshold, .threshold])
    #expect(list.view.contentInset.top == 20 + ListPull.band)
  }

  /// In a list that SwiftUI draws: the refresh ended, and a finger still has the list in the space.
  @Test func aRefreshThatEndsUnderAFingerWaitsForTheLift() async {
    let list = Pulled()
    list.draw(to: 100)
    list.lift()
    list.scroll(to: ListPull.band)
    list.draw(to: 110)
    let end = Task { await list.pull.endOnceLetGo() }
    try? await Task.sleep(for: .milliseconds(200))
    #expect(list.view.contentInset.top == 20 + ListPull.band && list.open == 110, "the space went under the finger")
    list.lift()
    await end.value
    #expect(list.view.contentInset.top == 20 && !list.pull.isRunning && list.wentBack && list.asked == 1)
  }

  /// VoiceOver's "Refresh": the list stays where it is, and no space opens.
  @Test func withoutAPullItRefreshesWhereTheListStands() {
    let list = Pulled()
    list.scroll(to: -300)
    list.pull.run()
    list.pull.run()
    #expect(list.asked == 1 && list.open == -300 && list.view.contentInset.top == 20)
    #expect(!list.pull.end() && !list.pull.isRunning)
    list.pull.run()
    #expect(list.asked == 2)
  }

  // MARK: - The drawings

  /// The moon drawn down from the planet flies up over it, onto its orbit, and goes round from there.
  @Test func theMoonLetGoFliesOntoItsOrbit() async throws {
    let screen = UIViewController()
    let window = try HomeLatePictureTests.window(showing: screen)
    defer { window.isHidden = true }
    let planet = LoadingPlanetView(size: .regular)
    screen.view.addSubview(planet)
    planet.takeOver(from: LoadingPlanetView.Slung(planet: -20, moon: 30))
    CATransaction.flush()
    let moon = planet.moon
    let left = LoadingPlanet.Size.regular.orbit.place(0).point
    var way = [moon.presentation()?.position ?? left]
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(10))
      way.append(moon.presentation()?.position ?? left)
    }
    #expect(way.contains { $0.y < 0 && $0.x > left.x }, "it stood on its orbit at once")
    try await Task.sleep(for: .milliseconds(400))
    let after = try #require(moon.presentation()?.position)
    #expect(after != left && hypot(after.x - left.x, after.y - left.y) < 20, "it does not go round")
  }

  @Test func noPullIsDrawnAsTheOneBefore() {
    let names = (0..<200).map { _ in PullDrawing.next().name }
    #expect(zip(names, names.dropFirst()).allSatisfy { $0 != $1 })
    #expect(Set(names) == ["orbit", "sunrise", "cells", "sling"])
  }

  /// Nothing before the pull, more on the way, and the same at a distance whichever way the finger came.
  @Test(arguments: ["orbit", "sunrise", "cells", "sling", "calm"])
  func aDrawingFollowsTheDistance(name: String) throws {
    let drawing = try #require((PullDrawing.all + [.calm]).first { $0.name == name })
    let way = [0.1, 0.5, 0.9, 1.3]
    let down = try way.map { try Self.picture(of: drawing, reach: $0) }
    let back = try way.reversed().map { try Self.picture(of: drawing, reach: $0) }
    #expect(down == back.reversed())
    #expect(Set(down).count == way.count, "it stands still")
    #expect(try Self.picture(of: drawing, reach: 0).allSatisfy { $0 == 0 }, "something is there before the pull")
  }

  /// The bytes of what is drawn into the space.
  private static func picture(of drawing: PullDrawing, reach: CGFloat) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 110 * 96 * 4)
    let open = reach * PullReach.threshold
    try bytes.withUnsafeMutableBytes { bytes in
      let context = try #require(
        CGContext(
          data: bytes.baseAddress, width: 110, height: 96, bitsPerComponent: 8, bytesPerRow: 110 * 4,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setShouldAntialias(false)
      context.translateBy(x: 55, y: 0)
      context.clip(to: CGRect(x: -55, y: 0, width: 110, height: open))
      drawing.draw(PullCanvas(context: context, open: open, tint: UIColor.red.cgColor, isOnPicture: false), reach)
    }
    return bytes
  }
}

/// Says what was asked of it.
private final class CountedTap: UIImpactFeedbackGenerator {
  private(set) var calls: [String] = []

  override func prepare() { calls.append("prepare") }
  override func impactOccurred() { calls.append("tap") }
  override func impactOccurred(intensity: CGFloat) { calls.append("tap") }
}

/// A list of 2,000 points at its top, 20 points under a bar, that a finger pulls.
@MainActor
private final class Pulled {
  let view = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
  private(set) lazy var pull: ListPull = {
    let pull = ListPull(view) { [weak self] in self?.asked += 1 }
    pull.motion = { [weak self] in (decelerating: false, tracking: self?.isTouched == true) }
    pull.feel = { [weak self] in self?.felt.append($0) }
    pull.goes = { [weak self] _, _ in self?.wentBack = true }
    return pull
  }()
  private(set) var asked = 0
  private(set) var felt: [PullReach.Passed] = []
  private(set) var wentBack = false
  var isTouched = false

  init() {
    view.contentInsetAdjustmentBehavior = .never
    view.contentInset.top = 20
    view.contentSize = CGSize(width: 390, height: 2_000)
    view.contentOffset.y = -20
    _ = pull
  }

  /// How far the first row stands below its place.
  var open: CGFloat { -20 - view.contentOffset.y }

  var showsPlanet: Bool { view.subviews.contains { $0 is PullView && !$0.isHidden } }

  func scroll(to way: CGFloat) { view.contentOffset.y = -20 - way }

  /// The finger draws the list on, in steps of a fast one.
  func draw(to way: CGFloat) {
    isTouched = true
    let from = open
    for step in 1...4 { scroll(to: from + (way - from) * CGFloat(step) / 4) }
  }

  func lift() {
    isTouched = false
    pull.lifted()
  }
}
