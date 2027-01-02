import AstrenzaDesign
import CoreGraphics
import UIKit

/// One of the ways the planet is drawn now and then while something loads (docs/spec.md, "Small surprises"; decision
/// 0011). It says what turns; `LoadingPlanetView` moves it.
struct PlanetKind: Sendable {
  let name: String
  /// How often it is picked, 1 being always. What all of them leave is today's planet.
  let share: Double
  /// Draws one size of it, for each of the colours.
  let draw: @Sendable (_ size: LoadingPlanet.Size) -> (_ tint: PlanetTint) -> PlanetScene

  static let all = [comet, night, ring, hare]

  /// The one that a throw between 0 and 1 picks, nil being today's planet.
  static func picked(by chance: Double, _ often: HowOften = .asMeant) -> PlanetKind? {
    often.pick(from: all, by: chance) { $0.share }
  }
}

/// What the moon and the orbit are drawn in: the app's accent colour, or white over a picture.
enum PlanetTint: Hashable, Sendable {
  case accent(Accent, isDark: Bool)
  case picture

  /// The app's accent colour in this look.
  init(_ look: UITraitCollection) { self = .accent(look.accent, isDark: look.userInterfaceStyle == .dark) }

  var color: LaunchColor {
    switch self {
    case .accent(let accent, let isDark): LaunchColor(accent.words.value(isDark: isDark, isStrong: false))
    case .picture: LaunchColor(0xFFFFFF)
    }
  }
}

/// The pictures of a kind for every size, in one accent colour and over a picture, made once.
struct PlanetFilm: Sendable {
  private struct Look: Hashable {
    let size: LoadingPlanet.Size
    let tint: PlanetTint
  }

  /// The kind, and the accent it was made in. Whoever chooses another meanwhile sees today's planet until the next one.
  struct Key: Hashable {
    let name: String
    let accent: Accent
  }

  let key: Key
  /// Of the kind.
  var name: String { key.name }
  private let scenes: [Look: PlanetScene]

  init(_ kind: PlanetKind, in accent: Accent) {
    let tints = [PlanetTint.accent(accent, isDark: false), .accent(accent, isDark: true), .picture]
    var scenes: [Look: PlanetScene] = [:]
    for size in [LoadingPlanet.Size.small, .picture, .regular] {
      let scene = kind.draw(size)
      for tint in tints { scenes[Look(size: size, tint: tint)] = scene(tint) }
    }
    (key, self.scenes) = (Key(name: kind.name, accent: accent), scenes)
  }

  func scene(_ size: LoadingPlanet.Size, _ tint: PlanetTint) -> PlanetScene? { scenes[Look(size: size, tint: tint)] }
}

/// Cells as large as the orbit's dots round the middle, and how much of the tint each has. Where two fall on one place,
/// the stronger one stays.
struct PlanetGlow {
  /// How far the cells reach from the middle one, to each side.
  let reach: (across: Int, down: Int)
  private let cell: CGFloat
  private var parts: [Double]

  init(_ size: LoadingPlanet.Size) {
    cell = size.orbit.dot
    let across = Int((size.orbit.width / cell).rounded(.up)) + 1
    reach = (across, across / 2)
    parts = Array(repeating: 0, count: (reach.across * 2 + 1) * (reach.down * 2 + 1))
  }

  var columns: Int { reach.across * 2 + 1 }
  var rows: Int { reach.down * 2 + 1 }

  /// The cell at `point` and those nearer to it than `radius` cells. Nothing under the planet when it `isBehind`.
  mutating func put(_ point: CGPoint, _ part: Double, radius: Double = 0, isBehind: Bool) {
    let (x, y) = (Double(point.x / cell), Double(point.y / cell))
    let (column, row) = (Int(x.rounded()), Int(y.rounded()))
    for near in (column - 1)...(column + 1) {
      for below in (row - 1)...(row + 1) {
        guard (near, below) == (column, row) || hypot(Double(near) - x, Double(below) - y) <= radius,
          abs(near) <= reach.across, abs(below) <= reach.down,
          !isBehind || !TurningPlanet.covers(CGPoint(x: near, y: below), cell: 1)
        else { continue }
        let index = (below + reach.down) * columns + near + reach.across
        parts[index] = max(parts[index], part)
      }
    }
  }

  func draw(_ color: LaunchColor, in cells: inout LaunchCells) {
    for (index, part) in parts.enumerated() where part > 0 {
      cells.set(index % columns, index / columns, color, alpha: part)
    }
  }
}

extension PlanetStrip {
  /// A picture for each of the glows, which go round with the moon.
  init(_ glows: [PlanetGlow], of size: LoadingPlanet.Size, in tint: PlanetTint, seconds: Double) {
    self.init(
      columns: glows[0].columns, rows: glows[0].rows, cell: size.orbit.dot, steps: glows.count, seconds: seconds
    ) { step, cells in glows[step].draw(tint.color, in: &cells) }
  }
}
