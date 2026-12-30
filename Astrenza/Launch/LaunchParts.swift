import CoreGraphics
import QuartzCore

/// The planet's cells as it turns, also further away.
enum LaunchGlobe {
  struct Cell {
    let column: Int
    let row: Int
    let ground: TurningPlanet.Ground
    let isShaded: Bool

    var color: LaunchColor { LaunchColor(isShaded ? ground.shade : ground.color) }
  }

  /// `side`: how many cells it is across, an odd number up to its own 17; its cells are counted from its own corner.
  static func cells(face: Int, side: Int = TurningPlanet.side) -> [Cell] {
    let (whole, half) = (TurningPlanet.side, Double(side) / 2)
    return (0..<side).flatMap { line -> [Cell] in
      let row = TurningPlanet.rows[side == whole ? line : (line * 2 + 1) * whole / (side * 2)]
      let width: Int
      if side == whole {
        width = row.cells.count
      } else if side == 3 {
        width = [1, 3, 1][line]
      } else {
        let across = max(half * half - pow(Double(line) + 0.5 - half, 2), 0).squareRoot() * 2
        width = max(Int(((across - Double(side)) / 2).snapped(1)) * 2 + side, 1)
      }
      return (0..<width).map { column in
        let at = (column * 2 + 1) * row.cells.count / (width * 2)
        let turned = (at * 2 + 1) * whole / (row.cells.count * 2) - face
        let place = (turned % (whole * 2) + whole * 2) % (whole * 2)
        let near = place < whole ? place : whole * 2 - 1 - place
        return Cell(
          column: (side - width) / 2 + column, row: line,
          ground: row.cells[(near * 2 + 1) * row.cells.count / (whole * 2)],
          isShaded: at >= row.cells.count - row.shaded)
      }
    }
  }
}

/// The dots of the orbit and the moon on it.
@MainActor
struct LaunchSystem {
  /// What lies over what: the way behind the planet, the planet, the way before it.
  enum Depth {
    static let behind = CGFloat(1)
    static let body = CGFloat(2)
    /// What lies on the planet.
    static let cake = CGFloat(2.5)
    static let before = CGFloat(3)

    static func moon(isBehind: Bool) -> CGFloat { isBehind ? 1.5 : 4 }
  }

  let orbit: LaunchOrbit
  let dots: [CALayer]
  let moon: CALayer
  private let stage: LaunchStage

  /// Around the planet's place, in `layer`.
  init(_ stage: LaunchStage, in layer: CALayer, orbit: LaunchOrbit = LaunchOrbit()) {
    (self.stage, self.orbit) = (stage, orbit)
    dots = (0..<LaunchOrbit.dots).map { index in
      let dot = stage.dot(4, stage.colors.tint)
      let place = orbit.place(Double(index) / Double(LaunchOrbit.dots))
      (dot.position, dot.zPosition) = (place.point, place.isBehind ? Depth.behind : Depth.before)
      layer.addSublayer(dot)
      return dot
    }
    moon = stage.moon()
    moon.position = orbit.place(0).point
    layer.addSublayer(moon)
  }

  /// How light the dots are; `turn`: where on the way round one stands.
  func light(_ stretch: LaunchStage.Stretch, _ alpha: (_ time: Double, _ turn: Double) -> Double) {
    for (index, dot) in dots.enumerated() {
      stage.fade(dot, stretch) { alpha($0, Double(index) / Double(LaunchOrbit.dots)) }
    }
  }

  /// Where the moon stands on its way round; nil: it is not there. `reach`: how far the orbit is opened.
  func go(
    _ stretch: LaunchStage.Stretch, isSmooth: Bool = false, reach: (Double) -> Double = { _ in 1 },
    _ turn: (Double) -> Double?
  ) {
    func place(_ time: Double) -> LaunchOrbit.Place {
      let far = reach(time)
      let opened = LaunchOrbit(width: orbit.width * far, height: orbit.height * far, tilt: orbit.tilt)
      return opened.place(turn(time) ?? 0)
    }
    stage.move(moon, stretch, stepped: !isSmooth) { place($0).point }
    stage.play(moon, "zPosition", stretch, stepped: true) { Depth.moon(isBehind: place($0).isBehind) }
    stage.show(moon, stretch) { turn($0) != nil }
  }
}

/// A start or a joke: what it puts on the stage, and what becomes of it.
@MainActor
protocol LaunchDrawing {
  /// Where the words stand that say what is waited for, when that takes long.
  var waiting: LaunchLine { get }

  /// Home's posts stand since `time`. `after`: how long that took since the app was opened; nil where nobody can say.
  func homeStands(at time: Double, after seconds: Double?)

  /// Gives way to Home.
  func leave(_ stretch: LaunchStage.Stretch)
}

extension LaunchLine {
  /// Under the name.
  static let usual = LaunchLine(baseline: LaunchPlace.y + 188, block: LaunchPlace.y + 172)
}

extension LaunchDrawing {
  var waiting: LaunchLine { .usual }

  func homeStands(at time: Double, after seconds: Double?) {}
}

/// What an everyday start leaves to the opening after it.
@MainActor
struct LaunchParts {
  /// The planet or what stands in its place, each around the middle.
  let body: [CALayer]
  let system: LaunchSystem
  /// How light the orbit's dots are.
  let light: Double
  /// How far all of it reaches over the middle, in points.
  var height = LaunchPlace.planet / 2
  /// Where the moon is on its way round.
  let turn: (Double) -> Double
}
