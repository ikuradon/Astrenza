import AstrenzaDesign
import QuartzCore
import SwiftUI
import TimelineSources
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
  /// How much of it is there: so much of the orbit is lit. Nil: nobody knows.
  var share: LoadingShare?
  /// Which planet it is: the one of all others, but on the page where one is chosen.
  var pick = PlanetPick.shared

  var body: some View {
    Drawing(size: size, isOnPicture: isOnPicture, wait: wait, part: share?.part, pick: pick)
      .frame(width: size.room.width, height: size.room.height)
      .accessibilityElement()
      .accessibilityLabel("Loading")
      .accessibilityValue(share)
  }

  private struct Drawing: UIViewRepresentable {
    let size: Size
    let isOnPicture: Bool
    let wait: PictureWait?
    let part: Double?
    let pick: PlanetPick

    func makeUIView(context: Context) -> LoadingPlanetView { LoadingPlanetView(size: size, wait: wait, pick: pick) }

    func updateUIView(_ view: LoadingPlanetView, context: Context) {
      view.tintColor = isOnPicture ? .white : nil
      view.part = part
    }
  }
}

/// The planet with a line that says what is on its way, in the middle of the place it is to fill.
struct LoadingNote: View {
  let text: LocalizedStringKey
  let share: LoadingShare?

  init(_ text: LocalizedStringKey, share: LoadingShare? = nil) { (self.text, self.share) = (text, share) }

  var body: some View {
    VStack(spacing: 16) {
      // The line says it.
      LoadingPlanet(share: share).accessibilityHidden(true)
      Text(text)
        .accessibilityValue(share)
        .font(.role(.banner))
        .foregroundStyle(.textSecondary)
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
  /// Whom it waits for, when it is known.
  var relays: RelayWait?
  @State private var isLate = false

  var body: some View {
    ZStack {
      Color.clear
      if isLate { LoadingPlanet(share: LoadingShare(relays?.answers)) }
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
    let (point, isBehind) = point(turn)
    return (CGPoint(x: point.x.rounded(), y: point.y.rounded()), isBehind)
  }

  func point(_ turn: CGFloat) -> (point: CGPoint, isBehind: Bool) {
    let angle = .pi - turn * 2 * .pi
    let (across, down) = (width * cos(angle), height * sin(angle))
    let turn = tilt * .pi / 180
    return (
      CGPoint(x: across * cos(turn) - down * sin(turn), y: across * sin(turn) + down * cos(turn)), sin(angle) < -0.001
    )
  }
}

/// What `LoadingPlanet` draws: the scene of today's planet, or of another kind while that one is picked (`PlanetPick`).
/// The ball in the middle has its own colours; the orbit and the moon have the view's tint.
final class LoadingPlanetView: MovingView {
  private let size: LoadingPlanet.Size
  private var orbit: PlanetOrbit { size.orbit }
  private let wait: PictureWait?
  private let pick: PlanetPick
  /// Nil while nothing turns, and for today's planet.
  private var film: PlanetFilm?
  private var isTurning = false
  private var scene: PlanetScene
  /// How long the moon that a pull let go flies until the planet turns, in seconds.
  private var flight = 0.0
  /// Holds the layers around their middle, whatever the view's size.
  private let drawing = CALayer()
  private let ball = CALayer()
  private let behind = CAShapeLayer()
  private let before = CAShapeLayer()
  private let trail = CALayer()
  let moon = CAShapeLayer()
  private let guest = CALayer()
  private let eyes: PlanetEyes
  private let light: OrbitLight
  /// How much of what is waited for is there, up to 1; nil: nobody knows. A smaller part than before puts nothing out.
  var part: Double? { didSet { if part != oldValue { lightUp() } } }

  init(size: LoadingPlanet.Size, wait: PictureWait? = nil, pick: PlanetPick = .shared) {
    (self.size, self.wait, self.pick) = (size, wait, pick)
    scene = .today(size)
    eyes = PlanetEyes(cell: size.cell)
    light = OrbitLight(size.orbit, scene)
    super.init(frame: CGRect(origin: .zero, size: size.room))
    wait?.planet = self
    for picture in [ball, trail, guest] {
      picture.magnificationFilter = .nearest
      picture.minificationFilter = .nearest
    }
    (ball.zPosition, before.zPosition, trail.zPosition) = (2, 3, 3.5)
    for layer in [behind, ball, eyes.layer, before, trail, moon] + light.layers { drawing.addSublayer(layer) }
    moon.addSublayer(guest)
    layer.addSublayer(drawing)
    lay()
    registerForTraitChanges([UITraitUserInterfaceStyle.self, AccentTrait.self]) { (view: Self, _) in view.lay() }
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
    lay()
  }

  /// Puts the scene's pictures into the layers, in the view's tint.
  private func lay() {
    let tint = tintColor == .white ? PlanetTint.picture : PlanetTint(traitCollection)
    scene = film?.scene(size, tint) ?? .today(size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (layer, strip) in [(ball, scene.ball), (trail, scene.trail), (guest, scene.guest)] {
      layer.contents = strip?.picture
      layer.bounds.size = strip?.size ?? .zero
      layer.contentsRect = strip?.parts.first ?? .zero
    }
    behind.path = orbit.path(of: scene.dots.filter(\.isBehind))
    before.path = orbit.path(of: scene.dots.filter { !$0.isBehind })
    for layer in [behind, before] { layer.opacity = scene.light }
    moon.path = scene.guest == nil ? Self.round(orbit.moon) : nil
    // Where it stands when nothing moves: before the planet's side.
    let still = scene.way[scene.way.count * 3 / 8]
    (moon.position, moon.zPosition) = (still.point, Self.depth(isBehind: still.isBehind))
    let color = tintColor.resolvedColor(with: traitCollection).cgColor
    for layer in [behind, before, moon] { layer.fillColor = color }
    light.lay(scene, in: color)
    trail.opacity = light.ringLight
    CATransaction.commit()
  }

  // MARK: - Moving

  override func start(isStill: Bool) {
    if let wait {
      wait.begin()
      Self.come(layer, after: PictureWait.patience)
    }
    // The large one is the start's, which has surprises of its own.
    isTurning = !isStill && size != .large
    film = isTurning ? pick.begin() : nil
    lay()
    defer { lightUp() }
    guard !isStill else { return Self.breathe(drawing, from: 1, to: 0.45, lasting: 3) }
    for (layer, strip) in [(ball, scene.ball), (trail, scene.trail), (guest, scene.guest)] {
      if let strip { Self.turn(layer, through: ["contentsRect": strip.parts], lasting: strip.seconds, after: flight) }
    }
    light.turn(after: flight)
    let depths = scene.way.map { Self.depth(isBehind: $0.isBehind) }
    Self.turn(
      moon, through: ["position": scene.way.map(\.point), "zPosition": depths], lasting: scene.lap, after: flight)
    let hasEyes = [.small, .regular].contains(size) && scene.isIcon && FarSide.shared.hasSurprises
    if hasEyes { eyes.wait(for: scene, of: orbit, after: flight) }
    guard isTurning, pick === PlanetPick.shared else { return }
    if let kind = film.flatMap({ AppSurprise(planet: $0.name) }) {
      count(kind, after: flight + (wait == nil ? 0.5 : PictureWait.patience + 0.5))
    }
    if hasEyes { count(.eyes, after: flight + PlanetEyes.opens + 0.2) }
  }

  override func stop() {
    wait?.end()
    for layer in [layer, drawing, ball, behind, before, trail, moon, guest] { layer.removeAllAnimations() }
    eyes.close()
    light.close()
    guard isTurning else { return }
    isTurning = false
    pick.end()
  }

  private func lightUp() {
    guard window != nil, !isHidden else { return }
    if let part {
      light.show(part, isStill: Stillness.isOn)
    } else {
      light.goOut()
    }
    if trail.opacity != light.ringLight { trail.opacity = light.ringLight }
  }

  // MARK: - After a pull

  /// Whether it begins with the face with which the drawings of a pull end.
  var beginsAsTheIcon: Bool { scene.isIcon }

  /// Where a pull's drawing left the planet and its moon at the lift, if not where the planet turns.
  struct Slung {
    let planet: CGFloat
    let moon: CGFloat
  }

  /// Takes over from the drawing of a pull that was lifted, without a jump. They all end with the first face and with the
  /// moon at the left of its orbit, both a little brighter or larger than everywhere else; `slung`, from this view's
  /// middle, with the moon drawn down under the planet: that one flies up onto the orbit first.
  func takeOver(from slung: Slung? = nil) {
    flight = slung == nil ? 0 : Self.flight
    isHidden = true
    isHidden = false
    let flight = flight
    self.flight = 0
    guard window != nil, !Stillness.isOn else { return }
    for layer in [behind, before] {
      Self.once(layer, "opacity", through: [slung == nil ? 1 : 0, scene.light], lasting: slung == nil ? 0.4 : flight)
    }
    let ring = light.ringLight
    Self.once(
      trail, "opacity", through: slung == nil ? [0, ring] : [0, 0, ring], lasting: slung == nil ? 0.4 : flight)
    let larger = (orbit.moon + (slung == nil ? 2 : 3)) / orbit.moon
    Self.once(moon, "transform.scale", through: [larger, 1], lasting: slung == nil ? 0.25 : flight)
    guard let slung else { return }
    let end = orbit.place(0).point
    let (ways, left) = (Self.ways, Self.left)
    Self.flyHome(drawing, from: slung.planet)
    let path = zip(ways, left).map { way, left in
      CGPoint(
        x: end.x * (1 - left), y: (slung.moon - slung.planet) * left + end.y * (1 - left) - 34 * sin(way * .pi))
    }
    Self.once(moon, "position", through: path, lasting: flight)
  }

  /// How long the flight of a moon that was slung takes, in seconds.
  private static let flight = 0.45
  private static let ways = (0...27).map { CGFloat($0) / 27 }
  /// How much of the way is left, less and less of it in each step.
  private static let left = ways.map { pow(1 - $0, 3) }

  /// Leads a layer from `height` above or below its place to it, as the planet goes that was slung.
  static func flyHome(_ layer: CALayer, from height: CGFloat) {
    once(layer, "transform.translation.y", through: left.map { height * $0 }, lasting: flight)
  }

  // MARK: - Drawing

  /// The planet lies between.
  private static func depth(isBehind: Bool) -> CGFloat { isBehind ? 1 : 4 }

  /// A square without its corners, as round as a few cells can be.
  nonisolated static func round(_ width: CGFloat) -> CGPath {
    let corner = max((width / 4).rounded(.down), 1)
    let path = CGMutablePath()
    path.addRect(CGRect(x: -width / 2 + corner, y: -width / 2, width: width - corner * 2, height: width))
    path.addRect(CGRect(x: -width / 2, y: -width / 2 + corner, width: corner, height: width - corner * 2))
    path.addRect(CGRect(x: width / 2 - corner, y: -width / 2 + corner, width: corner, height: width - corner * 2))
    return path
  }
}
