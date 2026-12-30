import CoreGraphics
import QuartzCore

/// Pictures of one size side by side in a single one, shown step by step again and again.
struct PlanetStrip: Sendable {
  /// Nil only without memory.
  let picture: CGImage?
  /// The part of `picture` for each step.
  let parts: [CGRect]
  /// One of them, in points.
  let size: CGSize
  /// How long it takes from the first to the last.
  let seconds: Double

  init(_ picture: CGImage?, parts: [CGRect], size: CGSize, seconds: Double) {
    (self.picture, self.parts, self.size, self.seconds) = (picture, parts, size, seconds)
  }

  /// `steps` moments of a drawing of `columns` by `rows` cells, each as wide as `cell`.
  init(
    columns: Int, rows: Int, cell: CGFloat, steps: Int, seconds: Double, draw: (_ step: Int, inout LaunchCells) -> Void
  ) {
    var cells = LaunchCells(columns: columns, rows: rows)
    let shown = (0..<steps).map { step in cells.add { draw(step, &$0) } }
    self.init(
      cells.picture, parts: shown.map(cells.part),
      size: CGSize(width: CGFloat(columns) * cell, height: CGFloat(rows) * cell), seconds: seconds)
  }
}

/// What turns in a `LoadingPlanetView`, all of it round the middle.
struct PlanetScene: Sendable {
  /// A place on the way round, seen from the middle.
  typealias Place = (point: CGPoint, isBehind: Bool)

  /// What stands in the middle.
  var ball: PlanetStrip
  /// What goes round with the moon as one picture as wide as the way: a comet's tail, a ring.
  var trail: PlanetStrip?
  /// In place of the moon, which has the tint's colour.
  var guest: PlanetStrip?
  /// Where the moon is at each step, from the left of its orbit.
  var way: [Place]
  /// How long it takes to go round, in seconds.
  var lap = 3.0
  /// The orbit's dots that are seen, in the same order.
  var dots: [Place]
  /// How bright they are.
  var light = PlanetScene.light
  /// `trail` is the orbit, and no dots are seen.
  var isRing = false { didSet { if isRing { light = 0 } } }

  /// How bright the orbit is of today's planet.
  static let light: Float = 0.45

  /// The planet of the app's icon, which can open its eyes (`PlanetEyes`).
  var isIcon: Bool { ball.picture === TurningPlanet.strip }

  static func today(_ size: LoadingPlanet.Size) -> PlanetScene {
    let orbit = size.orbit
    return PlanetScene(ball: planet(size), way: orbit.places(32), dots: orbit.dots(besides: size))
  }

  static func planet(_ size: LoadingPlanet.Size) -> PlanetStrip {
    let faces = CGFloat(TurningPlanet.faces)
    return PlanetStrip(
      TurningPlanet.strip,
      parts: (0..<TurningPlanet.faces).map { CGRect(x: CGFloat($0) / faces, y: 0, width: 1 / faces, height: 1) },
      size: CGSize(width: CGFloat(TurningPlanet.side) * size.cell, height: CGFloat(TurningPlanet.side) * size.cell),
      seconds: 4)
  }
}

extension PlanetOrbit {
  /// The whole way round in `steps`.
  func places(_ steps: Int) -> [PlanetScene.Place] { (0..<steps).map { place($0, of: steps) } }

  /// The dots that a ball in the middle leaves to be seen. `isFree`: none lies before the ball either.
  func dots(besides size: LoadingPlanet.Size, isFree: Bool = false) -> [PlanetScene.Place] {
    places(dots).filter { place in
      if isFree { return hypot(place.point.x, place.point.y) >= CGFloat(TurningPlanet.side) / 2 * size.cell }
      let half = dot / 2 * 0.99
      let corners = [(-half, -half), (half, -half), (-half, half), (half, half)]
      return !place.isBehind
        || !corners.allSatisfy {
          TurningPlanet.covers(CGPoint(x: place.point.x + $0, y: place.point.y + $1), cell: size.cell)
        }
    }
  }
}

extension TurningPlanet {
  /// Whether a point, from the planet's middle, lies on it.
  static func covers(_ point: CGPoint, cell: CGFloat) -> Bool {
    let half = CGFloat(side) / 2
    let line = Int((point.y / cell + half).rounded(.down))
    guard rows.indices.contains(line) else { return false }
    return abs(point.x / cell) < CGFloat(rows[line].cells.count) / 2
  }
}
