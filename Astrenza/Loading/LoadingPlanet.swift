import QuartzCore
import SwiftUI
import UIKit

/// Something is on its way: the planet of the app's icon turns, and a moon goes round it on its orbit
/// (docs/spec.md, "While something loads"). With "Reduce Motion" it stands still and grows lighter and darker.
struct LoadingPlanet: View {
  enum Size {
    /// Beside a line of text.
    case small
    /// In the box of a picture: the lowest tile of a grid has room for it.
    case picture
    /// Alone in the place of a list, a conversation, or a video or picture in full screen.
    case regular
    /// The start of the app.
    case large

    /// The width of one of the planet's cells.
    var cell: CGFloat {
      switch self {
      case .small: 1
      case .picture: 4 / 3
      case .regular: 2
      case .large: 8
      }
    }

    var orbit: PlanetOrbit {
      switch self {
      case .small: PlanetOrbit(width: 15, height: 5, tilt: -18, dots: 12, dot: 1, moon: 3)
      case .picture: PlanetOrbit(width: 26, height: 7, tilt: -16, dots: 16, dot: 4 / 3, moon: 4)
      case .regular: PlanetOrbit(width: 40, height: 10, tilt: -16, dots: 20, dot: 2, moon: 6)
      case .large: PlanetOrbit(width: 122, height: 30, tilt: -16, dots: 28, dot: 4, moon: 12)
      }
    }

    /// The room it takes: the planet's height, and the orbit's width. A small one takes hardly more than the system's
    /// spinner, or a line beside it would wrap sooner and its row grow: its orbit ends in the 6 points beside it.
    var room: CGSize {
      let width = self == .small ? 22 : (orbit.width * 2 + orbit.moon).rounded()
      return CGSize(width: width, height: CGFloat(TurningPlanet.side) * cell)
    }
  }

  var size = Size.regular
  /// Over a picture or a video, on which the app's accent colour may be lost.
  var isOnPicture = false
  /// Shows only what takes a moment, and says since when.
  var wait: PictureWait?

  var body: some View {
    Drawing(size: size, isOnPicture: isOnPicture, wait: wait)
      .frame(width: size.room.width, height: size.room.height)
      .accessibilityElement()
      .accessibilityLabel("Loading")
  }

  private struct Drawing: UIViewRepresentable {
    let size: Size
    let isOnPicture: Bool
    let wait: PictureWait?

    func makeUIView(context: Context) -> LoadingPlanetView { LoadingPlanetView(size: size, wait: wait) }

    func updateUIView(_ view: LoadingPlanetView, context: Context) { view.tintColor = isOnPicture ? .white : nil }
  }
}

/// The planet with a line that says what is on its way, in the middle of the place it is to fill.
struct LoadingNote: View {
  let text: LocalizedStringKey

  init(_ text: LocalizedStringKey) { self.text = text }

  var body: some View {
    VStack(spacing: 16) {
      // The line says it.
      LoadingPlanet().accessibilityHidden(true)
      Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(.horizontal, 24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The planet alone in the place of a whole list or conversation, once that takes long enough to be worth it: most come
/// from the store before, and it would only flash.
struct LatePlanet: View {
  private static let delay = Duration.milliseconds(600)
  @State private var isLate = false

  var body: some View {
    ZStack {
      Color.clear
      if isLate { LoadingPlanet() }
    }
    .task {
      try? await Task.sleep(for: Self.delay)
      isLate = !Task.isCancelled
    }
  }
}

/// A tilted ellipse of dots, half of it behind the planet, in points.
struct PlanetOrbit {
  /// From its middle to its side, and to its top.
  let width: CGFloat
  let height: CGFloat
  /// In degrees.
  let tilt: CGFloat
  let dots: Int
  let dot: CGFloat
  let moon: CGFloat

  /// `step` of `steps` on the way round.
  func place(_ step: Int, of steps: Int) -> (point: CGPoint, isBehind: Bool) {
    place(CGFloat(step) / CGFloat(steps))
  }

  /// `turn` of the way round, from the orbit's left, 1 being the whole. From the middle, on whole points as everything in
  /// a drawing of cells.
  func place(_ turn: CGFloat) -> (point: CGPoint, isBehind: Bool) {
    let angle = .pi - turn * 2 * .pi
    let (across, down) = (width * cos(angle), height * sin(angle))
    let turn = tilt * .pi / 180
    let point = CGPoint(
      x: (across * cos(turn) - down * sin(turn)).rounded(), y: (across * sin(turn) + down * cos(turn)).rounded())
    return (point, sin(angle) < -0.001)
  }
}

/// What `LoadingPlanet` draws. The planet has its own colours; the orbit and the moon have the view's tint.
final class LoadingPlanetView: MovingView {
  /// How long a turn of the planet takes, and the moon's way round it, in seconds.
  private static let turn = 4.0
  private static let lap = 3.0
  /// The steps of the moon's way round.
  private static let steps = 32

  /// The orbit's brightness.
  static let light: Float = 0.45

  private let orbit: PlanetOrbit
  private let wait: PictureWait?
  /// How long the moon that a pull let go flies until the planet turns, in seconds.
  private var flight = 0.0
  /// Holds the layers around their middle, whatever the view's size.
  private let drawing = CALayer()
  private let planet = CALayer()
  private let behind = CAShapeLayer()
  private let before = CAShapeLayer()
  private let moon = CAShapeLayer()

  init(size: LoadingPlanet.Size, wait: PictureWait? = nil) {
    orbit = size.orbit
    self.wait = wait
    super.init(frame: CGRect(origin: .zero, size: size.room))
    wait?.planet = self
    let width = CGFloat(TurningPlanet.side) * size.cell
    planet.frame = CGRect(x: -width / 2, y: -width / 2, width: width, height: width)
    planet.contents = TurningPlanet.strip
    planet.contentsRect = Self.face(0)
    planet.magnificationFilter = .nearest
    planet.minificationFilter = .nearest
    planet.zPosition = 2
    (behind.path, before.path) = dots()
    for layer in [behind, before] { layer.opacity = Self.light }
    before.zPosition = 3
    moon.path = Self.round(orbit.moon)
    // Where it stands when nothing moves: before the planet's side.
    place(moon, at: Self.steps * 3 / 8)
    for layer in [behind, planet, before, moon] { drawing.addSublayer(layer) }
    layer.addSublayer(drawing)
    color()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    drawing.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
  }

  override func tintColorDidChange() {
    super.tintColorDidChange()
    color()
  }

  private func color() {
    for layer in [behind, before, moon] { layer.fillColor = tintColor.cgColor }
  }

  // MARK: - Moving

  override func start(isStill: Bool) {
    if let wait {
      wait.begin()
      Self.come(layer, after: PictureWait.patience)
    }
    guard !isStill else { return Self.breathe(drawing, from: 1, to: 0.45, lasting: 3) }
    let faces = (0..<TurningPlanet.faces).map(Self.face)
    Self.turn(planet, through: ["contentsRect": faces], lasting: Self.turn, after: flight)
    let places = (0..<Self.steps).map { orbit.place($0, of: Self.steps) }
    let depths = places.map { Self.depth(isBehind: $0.isBehind) }
    Self.turn(
      moon, through: ["position": places.map(\.point), "zPosition": depths], lasting: Self.lap, after: flight)
  }

  override func stop() {
    wait?.end()
    for layer in [layer, drawing, planet, moon, behind, before] { layer.removeAllAnimations() }
  }

  // MARK: - After a pull

  /// What the tests follow.
  var moonOnItsWay: CALayer? { moon.animationKeys() == nil ? nil : moon }

  /// Where a pull's drawing left the planet and its moon at the lift, if not where the planet turns.
  struct Slung {
    let planet: CGFloat
    let moon: CGFloat
  }

  /// Takes over from the drawing of a pull that was lifted, without a jump. They all end with the first face and with the
  /// moon at the left of its orbit, both a little brighter or larger than everywhere else; `slung`, from this view's
  /// middle, with the moon drawn down under the planet: that one flies up onto the orbit first.
  func takeOver(from slung: Slung? = nil) {
    flight = slung == nil ? 0 : 0.45
    isHidden = true
    isHidden = false
    let flight = flight
    self.flight = 0
    guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
    for layer in [behind, before] {
      Self.once(layer, "opacity", through: [slung == nil ? 1 : 0, Self.light], lasting: slung == nil ? 0.4 : flight)
    }
    let larger = (orbit.moon + (slung == nil ? 2 : 3)) / orbit.moon
    Self.once(moon, "transform.scale", through: [larger, 1], lasting: slung == nil ? 0.25 : flight)
    guard let slung else { return }
    let end = orbit.place(0).point
    let ways = (0...27).map { CGFloat($0) / 27 }
    // How much of the way is left, less and less of it in each step.
    let left = ways.map { pow(1 - $0, 3) }
    Self.once(drawing, "transform.translation.y", through: left.map { slung.planet * $0 }, lasting: flight)
    let path = zip(ways, left).map { way, left in
      CGPoint(
        x: end.x * (1 - left), y: (slung.moon - slung.planet) * left + end.y * (1 - left) - 34 * sin(way * .pi))
    }
    Self.once(moon, "position", through: path, lasting: flight)
  }

  // MARK: - Drawing

  /// The part of the strip that shows one face.
  private static func face(_ index: Int) -> CGRect {
    CGRect(x: CGFloat(index) / CGFloat(TurningPlanet.faces), y: 0, width: 1 / CGFloat(TurningPlanet.faces), height: 1)
  }

  /// The planet lies between.
  private static func depth(isBehind: Bool) -> CGFloat { isBehind ? 1 : 4 }

  private func place(_ layer: CALayer, at step: Int) {
    let (point, isBehind) = orbit.place(step, of: Self.steps)
    (layer.position, layer.zPosition) = (point, Self.depth(isBehind: isBehind))
  }

  /// The orbit's dots behind the planet, and those before it.
  private func dots() -> (behind: CGPath, before: CGPath) {
    let (behind, before) = (CGMutablePath(), CGMutablePath())
    for dot in 0..<orbit.dots {
      let (point, isBehind) = orbit.place(dot, of: orbit.dots)
      let half = orbit.dot / 2
      (isBehind ? behind : before)
        .addRect(CGRect(x: point.x - half, y: point.y - half, width: orbit.dot, height: orbit.dot))
    }
    return (behind, before)
  }

  /// A square without its corners, as round as a few cells can be.
  static func round(_ width: CGFloat) -> CGPath {
    let corner = max((width / 4).rounded(.down), 1)
    let path = CGMutablePath()
    path.addRect(CGRect(x: -width / 2 + corner, y: -width / 2, width: width - corner * 2, height: width))
    path.addRect(CGRect(x: -width / 2, y: -width / 2 + corner, width: corner, height: width - corner * 2))
    path.addRect(CGRect(x: width / 2 - corner, y: -width / 2 + corner, width: corner, height: width - corner * 2))
    return path
  }
}
