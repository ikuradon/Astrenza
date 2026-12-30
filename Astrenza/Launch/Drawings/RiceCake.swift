import CoreGraphics
import QuartzCore

/// New Year's rice cake with its orange, on top of the planet: that is the large one under it. One picture that comes
/// down on an everyday start, and is a part of the planet from then on, wherever the opening takes that.
@MainActor
enum RiceCake {
  private static let rows = [
    "......ggg....", ".....gg......", "....ooooo....", "...oyyoooo...", "...oyooooo...", "...oooooor...",
    ".cccooorrccs.", "cccccccccccss", "ccccccccccsss", ".cccccccssss.",
  ]
  /// What it casts on the planet once it lies there.
  private static let shade = "..SSSSSSSSS.."
  private static let colors: [Character: LaunchColor] = [
    "c": .cloud, "s": .sand, "S": .sandShade, "r": .band, "g": LaunchColor(0x4FBDB8), "o": LaunchColor(0xFF9147),
    "y": LaunchColor(0xFFC65C),
  ]
  /// How far it reaches over the planet's middle.
  static let height = 132.0

  /// `intro`: how long planet and name take to come together.
  static func put(on parts: LaunchParts, _ stage: LaunchStage, intro: Double) -> LaunchParts {
    let (coming, fall) = (LaunchStage.Stretch.intro(intro), (from: intro * 0.5, to: intro * 0.8))
    let cake = stage.film(
      columns: shade.count, rows: rows.count + 1, at: .zero, coming, key: { $0 < fall.to ? 0 : 1 },
      draw: { time, cells in
        for (row, line) in (time < fall.to ? rows : rows + [shade]).enumerated() {
          for (column, sign) in line.enumerated() {
            if let color = colors[sign] { cells.set(column, row, color) }
          }
        }
      })
    // Around the planet's middle, for the openings.
    cake.anchorPoint = CGPoint(x: 0.5, y: height / Double(cake.bounds.height))
    cake.zPosition = LaunchSystem.Depth.cake
    stage.fade(cake, coming) { $0.part(fall.from, fall.from + 0.06) }
    stage.move(cake, coming, stepped: true) { time in
      let part = ((time - fall.from) / (fall.to - fall.from)).unit
      let above = (18 * (1 - part * (0.45 + 0.55 * part))).snapped(1) * 8
      let hop = time > fall.to && time < fall.to + 0.06 ? 8.0 : 0
      return CGPoint(x: LaunchPlace.x, y: LaunchPlace.y - above - hop)
    }
    stage.scene.addSublayer(cake)
    return LaunchParts(
      body: parts.body + [cake], system: parts.system, light: parts.light, height: height, turn: parts.turn)
  }
}
