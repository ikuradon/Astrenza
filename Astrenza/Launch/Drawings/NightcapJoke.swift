import CoreGraphics
import Foundation
import QuartzCore

/// Deep in the night the planet sleeps, with its moon at the end of a nightcap. It wakes up when Home comes.
@MainActor
struct NightcapJoke: LaunchDrawing {
  private static let cap = [
    ".........mmmm.......", ".......mmmmmmmmm....", "......mmmmmmmmmmmm..", ".....mmmmmmmmmMmmmm.",
    "....mmmmmmmmmMM..mmm", "...mmmmmmmmmmMM...mM", "...mmmmmmmmmmMM...mM", "..iiiiiiiiiiiii...mM",
    "..iiiiiiiiiiiii.....",
  ]

  private let stage: LaunchStage
  /// The planet and all it wears, around its middle.
  private let head = CALayer()
  private let asleep: CALayer
  private let awake: CALayer
  private let ball: CALayer
  private let bubble: CALayer
  private let stars: CALayer
  private let light: LaunchColor

  init(_ stage: LaunchStage) {
    self.stage = stage
    let all = LaunchStage.Stretch.all
    let come = { (time: Double) in time.part(0.02, 0.3).soft }
    let breath = { (time: Double) in sin((time - 0.3) * 2.6) }
    light = stage.colors.tint.mixed(stage.colors.isDark ? 0.59 : 0.47)
    stars = stage.stars(come)
    asleep = Self.asleep(stage)
    awake = Self.awake(stage)
    ball = stage.moon(24, light)
    bubble = Self.bubble(stage)
    stage.scene.addSublayer(stars)
    stage.scene.addSublayer(head)
    stage.fade(head, all, come)
    stage.move(head, all, stepped: true) { time in
      let sunk = (breath(time) * 1.4).snapped(1) * 2 + ((1 - come(time)) * 4).snapped(1) * 4
      return CGPoint(x: LaunchPlace.x, y: LaunchPlace.y + 20 + sunk)
    }
    awake.opacity = 0
    for layer in [asleep, awake, Self.nightcap(stage, light: light), ball, bubble] { head.addSublayer(layer) }
    stage.move(ball, all, stepped: true) { CGPoint(x: 84, y: -38 + breath($0).snapped(1) * 2) }
  }

  private static func asleep(_ stage: LaunchStage) -> CALayer {
    let layer = planet(stage) { cell in
      // Its colours sleep too.
      switch cell.ground {
      case .band: LaunchColor(cell.isShaded ? 0x45235F : 0x6B2C70)
      case .sand: LaunchColor(cell.isShaded ? 0x5B2A6B : 0x8F3D84)
      case .cloud: LaunchColor(cell.isShaded ? 0x6E2D74 : 0xA04A86)
      }
    }
    let lids = [-38.0, 18].flatMap { x in
      [
        CGRect(x: x - 2, y: -2, width: 4, height: 4), CGRect(x: x + 2, y: 2, width: 16, height: 4),
        CGRect(x: x + 18, y: -2, width: 4, height: 4),
      ]
    }
    layer.addSublayer(stage.shape(lids + [CGRect(x: -4, y: 18, width: 8, height: 4)], .cloud))
    return layer
  }

  private static func awake(_ stage: LaunchStage) -> CALayer {
    let layer = planet(stage) { $0.color }
    let eyes = [-38.0, 18].flatMap { x in
      [CGRect(x: x + 4, y: -14, width: 12, height: 28), CGRect(x: x, y: -10, width: 20, height: 20)]
    }
    let shine = [-38.0, 18].map { CGRect(x: $0 + 4, y: -10, width: 8, height: 8) }
    let mouth = CGRect(x: -4, y: 20, width: 8, height: 8)
    layer.addSublayer(stage.shape(eyes + [mouth], LaunchColor(0x3A1540)))
    layer.addSublayer(stage.shape(shine, LaunchColor(0xFFFFFF)))
    return layer
  }

  /// Around the layer's own place, for what is drawn on it.
  private static func planet(_ stage: LaunchStage, _ color: @escaping (LaunchGlobe.Cell) -> LaunchColor) -> CALayer {
    let (layer, half) = (CALayer(), LaunchPlace.planet / 2)
    layer.addSublayer(
      stage.film(
        columns: TurningPlanet.side, rows: TurningPlanet.side, at: CGPoint(x: -half, y: -half), .all,
        draw: { _, cells in
          for cell in LaunchGlobe.cells(face: 0) { cells.set(cell.column, cell.row, color(cell)) }
        }))
    return layer
  }

  private static func nightcap(_ stage: LaunchStage, light: LaunchColor) -> CALayer {
    let fold = stage.colors.tint.mixed(stage.colors.isDark ? -0.22 : -0.27)
    return stage.film(
      columns: 20, rows: cap.count, at: CGPoint(x: -68, y: -108), .all,
      draw: { _, cells in
        for (row, line) in cap.enumerated() {
          for (column, sign) in line.enumerated() where sign != "." {
            cells.set(column, row, sign == "m" ? stage.colors.tint : sign == "i" ? light : fold)
          }
        }
      })
  }

  /// It hangs at the nose and grows to the lower right.
  private static func bubble(_ stage: LaunchStage) -> CALayer {
    let skin = stage.colors.isDark ? stage.colors.tint.mixed(0.59) : stage.colors.tint
    let radius = { (time: Double) in
      10 + ((0.5 + 0.5 * sin((time - 0.55) * 2.6)) * 5).snapped(1) * 4 * time.part(0.2, 0.5)
    }
    return stage.film(
      columns: 18, rows: 18, cell: CGSize(width: 4, height: 4), at: CGPoint(x: -8, y: -4), .all,
      key: { Int((radius($0) * 4).rounded()) },
      draw: { time, cells in
        let radius = radius(time)
        let (x, y) = (16 + radius * 0.7, 16 + radius * 0.5)
        for row in 0..<18 {
          for column in 0..<18 {
            let far = hypot(Double(column) * 4 + 2 - x, Double(row) * 4 + 2 - y)
            guard far <= radius else { continue }
            let isSkin = far > radius - 4
            cells.set(column, row, isSkin ? skin : LaunchColor(0xEDEBFF), alpha: isSkin ? 0.95 : 0.5)
          }
        }
        cells.set(Int((x - radius * 0.4) / 4), Int((y - radius * 0.5) / 4), LaunchColor(0xFFFFFF))
      })
  }

  /// The bubble bursts, and the eyes open.
  func leave(_ stretch: LaunchStage.Stretch) {
    bubble.isHidden = true
    for index in 0..<7 {
      let drop = stage.dot(4, light)
      let angle = Double(index) / 7 * 2 * .pi
      stage.move(drop, stretch) { time in
        let far = 14 + stretch.part(time) * 70
        return CGPoint(x: 24 + cos(angle) * far, y: 22 + sin(angle) * far)
      }
      stage.fade(drop, stretch) { 1 - stretch.part($0) / 0.3 }
      head.addSublayer(drop)
    }
    stage.show(asleep, stretch) { stretch.part($0) <= 0.12 }
    stage.show(awake, stretch) { stretch.part($0) > 0.12 }
    stage.move(ball, stretch, stepped: true) { CGPoint(x: 84, y: stretch.part($0) > 0.12 ? -42 : -38) }
    stage.fade(stage.sheet, stretch) { 1 - stretch.part($0).part(0.55, 0.85) }
    stage.fade(stage.scene, stretch) { 1 - stretch.part($0).part(0.7, 1) }
  }
}
