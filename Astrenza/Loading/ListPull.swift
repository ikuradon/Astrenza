import TimelineSources
import UIKit

/// The pull of a list (docs/spec.md, "A pull"; decision 0011), the same for every one: a finger that draws the list down
/// opens a space above its first row, a lift beyond the threshold refreshes, and the planet turns in the space until
/// that ended.
///
/// The finger, the list's resistance and its way back stay UIKit's. This reads the list's offset and where its own pan
/// ends, adds the space to the list's inset at the lift and takes it out at the end.
@MainActor
final class ListPull: NSObject {
  /// The height of the space in which the planet turns.
  nonisolated static let band: CGFloat = 74

  private enum Phase {
    case rest
    /// The finger has the list below its place, or let it go and it goes back.
    case pulled
    /// Lifted beyond the threshold: the space is part of the list's inset.
    case open
    /// The refresh ended with the space on the screen: the list goes back to its top.
    case closing
  }

  /// The refresh began, by a pull or without one, and has not ended.
  private(set) var isRunning = false
  /// A finger begins to pull, or draws the list beyond the space of a refresh that runs.
  var pulls: () -> Void = {}
  /// Whether a finger is on the list, and whether it glides or bounces.
  var motion: () -> (decelerating: Bool, tracking: Bool)
  /// Whether something of any colour lies under the space.
  var isOnPicture: () -> Bool = { false }
  /// What the finger feels.
  var feel: (PullReach.Passed) -> Void
  /// Takes the list back to its top.
  var goes: (_ list: UIScrollView, _ top: CGPoint) -> Void = { $0.setContentOffset($1, animated: $0.window != nil) }

  private weak var list: UIScrollView?
  private let refresh: () -> Void
  private let view = PullView()
  /// Whom the pull waits for (`ListPulls.relays`).
  var relays: RelayWait? { didSet { view.share = { [relays] in LoadingShare(relays?.answers) } } }
  private let feedback = PullFeedback()
  private var phase = Phase.rest
  private var reach = PullReach()
  private var watch: NSKeyValueObservation?
  private var changesInset = false

  init(_ list: UIScrollView, refresh: @escaping () -> Void) {
    self.list = list
    self.refresh = refresh
    motion = { [weak list] in (list?.isDecelerating == true, list?.isTracking == true) }
    feel = { [feedback] in feedback.play($0) }
    super.init()
    list.addSubview(view)
    list.panGestureRecognizer.addTarget(self, action: #selector(panned))
    watch = list.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.follow() } }
  }

  /// Lets go of the list, which another one pulls from now on.
  func leave() {
    watch = nil
    list?.panGestureRecognizer.removeTarget(self, action: #selector(panned))
    view.removeFromSuperview()
  }

  /// Refreshes where the list stands, without a space: for whoever cannot pull.
  func run() {
    guard !isRunning else { return }
    isRunning = true
    refresh()
  }

  // MARK: - The finger

  @objc private func panned(_ pan: UIPanGestureRecognizer) {
    switch pan.state {
    case .ended: lifted()
    // Something else took the finger, a call for example: nobody lifted it.
    case .cancelled, .failed:
      reach = PullReach()
      follow(isLifted: true)
    default: break
    }
  }

  /// The finger was lifted. Also what the tests call for it.
  func lifted() {
    let refreshes = phase == .pulled && reach.refreshes
    reach = PullReach()
    guard refreshes else { return follow(isLifted: true) }
    phase = .open
    changeInset(by: Self.band)
    view.planetTakesOver()
    follow()
    run()
  }

  /// How far the list's first row stands below its place: the space, a refresh's one included. UIKit may rest a list a
  /// fraction of a point off its top.
  private var opened: CGFloat {
    guard let list else { return 0 }
    let open = top - list.contentOffset.y
    return open > 1 ? open : 0
  }

  /// The offset at which the first row is in its place.
  private var top: CGFloat {
    -(list?.adjustedContentInset.top ?? 0) + (phase == .open ? Self.band : 0)
  }

  /// Whenever the list moved, whatever moved it: in the same frame, so nothing lags behind the finger.
  private func follow(isLifted: Bool = false) {
    guard !changesInset else { return }
    let (open, isTouched) = (opened, !isLifted && motion().tracking)
    switch phase {
    case .rest:
      // Not in the bounce of a fling to the top.
      guard open > 0, isTouched else { return }
      begin()
    // The finger caught the list on its way back and draws it down again.
    case .closing where isTouched && open > Self.band + 1: begin()
    // Pulled again while the planet turns: the refresh that runs is the one it gets.
    case .open where isTouched && open > Self.band + 1: pulls()
    case .pulled where open == 0 && !isTouched, .closing where open == 0:
      phase = .rest
      return view.rest()
    default: break
    }
    if phase == .pulled, isTouched, let passed = reach.pull(to: Double(open)) { feel(passed) }
    place(open)
  }

  private func begin() {
    phase = .pulled
    view.begin(PullDrawing.next())
    feedback.prepare()
    pulls()
  }

  private func place(_ open: CGFloat) {
    guard let list else { return }
    let space = CGRect(x: 0, y: list.contentOffset.y - top, width: list.bounds.width, height: open)
    UIView.performWithoutAnimation {
      view.place(
        in: space, reach: open / PullReach.threshold, isOnPicture: isOnPicture(), leaves: phase == .closing)
    }
  }

  // MARK: - The end

  /// Whether a finger has the list in the space of a refresh, which then ends at the lift. UIKit places a list under a
  /// finger by how far it stands beyond its inset: without the space it would jump with the finger's next movement.
  var isHeld: Bool { phase == .open && opened > 0 && motion().tracking }

  /// Ends the refresh and takes the list back, as soon as no finger holds it.
  func endOnceLetGo() async {
    while isHeld { try? await Task.sleep(for: .milliseconds(50)) }
    end()
    goBack()
  }

  /// The refresh ended: the space is no part of the list's inset any more. Moves nothing: what of the space is on the
  /// screen stays there until `goBack()`. Not for a list that `isHeld`. False when there was none.
  @discardableResult
  func end() -> Bool {
    isRunning = false
    guard phase == .open else { return false }
    phase = .closing
    changeInset(by: -Self.band)
    follow(isLifted: true)
    return true
  }

  /// Takes the list from what is left of the space back to its top. A bounce goes there by itself, and so does a finger
  /// that drew the list and is lifted. One that only rested on it stops the way back and says nothing when it is lifted:
  /// so this looks again as long as the list stands above its top.
  func goBack() {
    guard phase == .closing else { return }
    goBackAtRest()
    Task { [weak self] in
      while let before = self?.offsetWhileClosing {
        try? await Task.sleep(for: .milliseconds(150))
        if self?.offsetWhileClosing == before { self?.goBackAtRest() }
      }
    }
  }

  private var offsetWhileClosing: CGFloat? { phase == .closing ? list?.contentOffset.y : nil }

  private func goBackAtRest() {
    let motion = motion()
    guard let list, !motion.tracking, !motion.decelerating else { return }
    goes(list, CGPoint(x: list.contentOffset.x, y: top))
  }

  /// UIKit moves a list that stands above its new top into its place, at once. Here it stays where it is, and nobody
  /// takes that move for its way back.
  private func changeInset(by change: CGFloat) {
    guard let list else { return }
    let offset = list.contentOffset
    changesInset = true
    list.contentInset.top += change
    if list.contentOffset != offset { list.contentOffset = offset }
    changesInset = false
  }
}

/// What the finger feels in a pull, and the only place that says so. Nothing while "Haptics" is "None" in the settings.
@MainActor
final class PullFeedback {
  private let threshold: UIImpactFeedbackGenerator
  private let back: UIImpactFeedbackGenerator

  init(
    threshold: UIImpactFeedbackGenerator = UIImpactFeedbackGenerator(style: .medium),
    back: UIImpactFeedbackGenerator = UIImpactFeedbackGenerator(style: .light)
  ) {
    (self.threshold, self.back) = (threshold, back)
  }

  /// A pull began: what follows is then felt without a delay.
  func prepare() {
    guard AppPreferences.shared.haptics != .none else { return }
    threshold.prepare()
    back.prepare()
  }

  func play(_ passed: PullReach.Passed) {
    if passed == .threshold { ActionSound.pull.play() }
    guard AppPreferences.shared.haptics != .none else { return }
    switch passed {
    case .threshold: threshold.impactOccurred()
    case .back: back.impactOccurred(intensity: 0.6)
    }
  }
}
