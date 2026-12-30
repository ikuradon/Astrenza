import QuartzCore

/// The part of the planet's orbit that is lit, as much of it as is there of what is waited for (docs/spec.md, "While
/// something loads"). Its dots light up one after the other, from the left on the moon's way, and none goes out before
/// the planet is gone. It lies over the orbit's own layers and changes one value of a layer for a dot (decision 0011).
@MainActor
final class OrbitLight {
  /// How long after another the next one lights up, in seconds.
  static let step = 0.06

  private let orbit: PlanetOrbit
  private let behind = CAShapeLayer()
  private let before = CAShapeLayer()
  /// A ring in place of the dots: its picture once more, as much of it as `cut` lets be seen, over a fainter one.
  private let ring = CALayer()
  private let cut = CAShapeLayer()
  private var scene: PlanetScene
  /// How many of the dots are lit.
  private(set) var lit = 0

  init(_ orbit: PlanetOrbit, _ scene: PlanetScene) {
    (self.orbit, self.scene) = (orbit, scene)
    (behind.zPosition, before.zPosition, ring.zPosition) = (0.5, 3.2, 3.6)
    ring.magnificationFilter = .nearest
    ring.minificationFilter = .nearest
    ring.mask = cut
    ring.isHidden = true
  }

  var layers: [CALayer] { [behind, before, ring] }

  /// How bright the ring itself is, beside what is lit of it.
  var ringLight: Float { scene.isRing && lit > 0 ? 0.35 : 1 }

  func lay(_ scene: PlanetScene, in color: CGColor) {
    self.scene = scene
    for layer in [behind, before] { layer.fillColor = color }
    ring.contents = scene.isRing ? scene.trail?.picture : nil
    ring.bounds.size = scene.isRing ? scene.trail?.size ?? .zero : .zero
    ring.contentsRect = scene.trail?.parts.first ?? .zero
    cut.position = CGPoint(x: ring.bounds.midX, y: ring.bounds.midY)
    put()
  }

  /// Turns with the ring it lies on, from `delay` seconds on.
  func turn(after delay: Double) {
    guard scene.isRing, let trail = scene.trail else { return }
    MovingView.turn(ring, through: ["contentsRect": trail.parts], lasting: trail.seconds, after: delay)
  }

  /// `part`: how much is there, up to 1. Lights the dots that are whole by then.
  func show(_ part: Double, isStill: Bool) {
    let next = min(Int((part * Double(count)).rounded(.down)), count)
    guard next > lit else { return }
    let steps = (lit + 1)...next
    light(next)
    guard !isStill else { return }
    for (layer, path) in lights {
      let animation = CAKeyframeAnimation(keyPath: "path")
      animation.values = steps.map(path)
      animation.calculationMode = .discrete
      animation.duration = Double(steps.count) * Self.step
      layer.add(animation, forKey: "lights up")
    }
  }

  /// All go out: another wait, of which nobody knows.
  func goOut() {
    light(0)
    for layer in [behind, before, cut] { layer.removeAllAnimations() }
  }

  /// The planet stops.
  func close() {
    goOut()
    ring.removeAllAnimations()
  }

  // MARK: - Drawing

  private var count: Int { scene.isRing ? orbit.dots : scene.dots.count }

  /// What shows so many of them.
  private var lights: [(layer: CAShapeLayer, path: (Int) -> CGPath)] {
    guard !scene.isRing else { return [(cut, { [orbit] in orbit.cells(of: $0) })] }
    let (orbit, dots) = (orbit, scene.dots)
    return [
      (behind, { orbit.path(of: dots.prefix($0).filter(\.isBehind)) }),
      (before, { orbit.path(of: dots.prefix($0).filter { !$0.isBehind }) }),
    ]
  }

  private func light(_ count: Int) {
    lit = count
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    put()
    CATransaction.commit()
  }

  private func put() {
    ring.isHidden = !scene.isRing || lit == 0
    for layer in [behind, before] { layer.isHidden = scene.isRing }
    for (layer, path) in lights { layer.path = path(lit) }
  }
}

extension PlanetOrbit {
  func path(of dots: some Sequence<PlanetScene.Place>) -> CGPath {
    let (path, half) = (CGMutablePath(), dot / 2)
    for place in dots {
      path.addRect(CGRect(x: place.point.x - half, y: place.point.y - half, width: dot, height: dot))
    }
    return path
  }

  /// The cells of a ring (`PlanetGlow`) that lie as far on the way round as the first `count` dots.
  fileprivate func cells(of count: Int) -> CGPath {
    let path = CGMutablePath()
    guard count > 0 else { return path }
    let reach = Int((width / dot).rounded(.up)) + 1
    for row in -reach / 2...reach / 2 {
      var first: Int?
      for column in -reach...reach + 1 {
        let isLit =
          column <= reach && turn(at: CGFloat(column) * dot, CGFloat(row) * dot) * CGFloat(dots) < CGFloat(count)
        if isLit, first == nil { first = column }
        guard !isLit, let from = first else { continue }
        path.addRect(
          CGRect(
            x: (CGFloat(from) - 0.5) * dot, y: (CGFloat(row) - 0.5) * dot, width: CGFloat(column - from) * dot,
            height: dot))
        first = nil
      }
    }
    return path
  }

  /// How far round a point lies, 1 being the whole way. From a little before the orbit's left on: the moon tilts a ring,
  /// and its tip would light up last.
  private func turn(at x: CGFloat, _ y: CGFloat) -> CGFloat {
    let tilt = tilt * .pi / 180
    let (across, down) = (x * cos(tilt) + y * sin(tilt), y * cos(tilt) - x * sin(tilt))
    let turn = (.pi - atan2(down / height, across / width)) / (2 * .pi)
    return (turn + 0.08).truncatingRemainder(dividingBy: 1)
  }
}
