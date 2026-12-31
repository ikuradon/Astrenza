import QuartzCore
import UIKit

/// A small drawing that moves by itself while something loads (decision 0011): its layers move by Core Animation, which
/// the system's render process runs. So it asks nothing of the app while it moves, and goes on while the app is busy.
/// Nothing runs while it is hidden or not in a window.
class MovingView: UIView {
  /// Seldom enough for a few steps a second, whatever the display could do.
  private static let frames = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)

  private var counting: [Task<Void, Never>] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    NotificationCenter.default.addObserver(
      self, selector: #selector(restart), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(restart), name: LowPower.changed, object: LowPower.shared)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var isHidden: Bool { didSet { if isHidden != oldValue { restart() } } }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    restart()
  }

  /// Begins anew with what it shows now.
  @objc final func restart() {
    for task in counting { task.cancel() }
    counting = []
    stop()
    if window != nil, !isHidden { start(isStill: Stillness.isOn) }
  }

  /// Sets the layers moving; `isStill`: with "Reduce Motion" and in Low Power Mode, where nothing may move.
  func start(isStill: Bool) {}

  /// Takes every animation off the layers.
  func stop() {}

  // MARK: - What was found

  /// `surprise` is to be seen here in `seconds`. It counts as found (docs/spec.md, "The far side of the moon") when it
  /// is on the screen then, or as soon as it comes there; nothing waits for one that was found before.
  final func count(_ surprise: AppSurprise, after seconds: Double) {
    guard !FarSide.shared.seen.contains(surprise) else { return }
    counting.append(
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(seconds))
        while !Task.isCancelled, let isOnScreen = self?.isOnScreen {
          if isOnScreen { return FarSide.shared.saw(surprise) }
          // Below the end of the screen, in a list that somebody may still move.
          try? await Task.sleep(for: .seconds(1))
        }
      })
  }

  private var isOnScreen: Bool {
    guard let window, window.windowScene?.activationState == .foregroundActive else { return false }
    return convert(bounds, to: window).intersects(window.bounds)
  }

  // MARK: - Layers

  /// Lets `layer` go through the steps of some of its values, by their key paths, again and again: one step after
  /// another without a way between, and all values together. Until `delay` seconds are over the layer has its own
  /// values: a first step that held until then would win over `once`.
  static func turn(_ layer: CALayer, through steps: [String: [Any]], lasting seconds: Double, after delay: Double = 0) {
    let turn = CAAnimationGroup()
    turn.animations = steps.map { path, values in
      let animation = CAKeyframeAnimation(keyPath: path)
      animation.values = values
      animation.calculationMode = .discrete
      animation.duration = seconds
      return animation
    }
    turn.duration = seconds
    if delay > 0 { turn.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay }
    add(turn, to: layer)
  }

  /// Leads one of `layer`'s values through `values`, evenly and once, over whatever else moves it. `isStepped`: from one
  /// to the next without a way between.
  static func once(
    _ layer: CALayer, _ path: String, through values: [Any], lasting seconds: Double, isStepped: Bool = false
  ) {
    let animation = CAKeyframeAnimation(keyPath: path)
    animation.values = values
    if isStepped { animation.calculationMode = .discrete }
    animation.duration = seconds
    layer.add(animation, forKey: "once \(path)")
  }

  /// Lets `layer` grow lighter and darker, `seconds` for each breath.
  static func breathe(_ layer: CALayer, from low: Float, to high: Float, lasting seconds: Double) {
    let animation = CABasicAnimation(keyPath: "opacity")
    (animation.fromValue, animation.toValue) = (low, high)
    animation.autoreverses = true
    animation.duration = seconds / 2
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    add(animation, to: layer)
  }

  /// Keeps `layer` out of sight for some seconds, and then lets it fade in.
  static func come(_ layer: CALayer, after seconds: Double) {
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 0
    animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + seconds
    animation.duration = 0.2
    animation.fillMode = .backwards
    layer.add(animation, forKey: "comes")
  }

  private static func add(_ animation: CAAnimation, to layer: CALayer) {
    animation.repeatCount = .infinity
    // The system takes the others off when the app leaves the screen.
    animation.isRemovedOnCompletion = false
    animation.preferredFrameRateRange = frames
    layer.add(animation, forKey: "moves")
  }
}
