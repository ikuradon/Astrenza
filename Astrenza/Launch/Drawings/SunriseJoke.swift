import CoreGraphics
import Foundation
import QuartzCore

/// The first sunrise of the year: the planet comes up over the horizon. In the end the screen opens along it, and the
/// sun goes on.
@MainActor
struct SunriseJoke: LaunchDrawing {
  private static let horizon = LaunchPlace.y + 24

  private let stage: LaunchStage
  /// The sky and the sea, each with what is drawn on it.
  private let sky = CALayer()
  private let sea = CALayer()
  /// The sun, and what is seen of it.
  private let air = CALayer()
  private let sun = CALayer()
  private var rays: [(layer: CALayer, alpha: (Double) -> Double)] = []

  init(_ stage: LaunchStage, year: Int) {
    self.stage = stage
    let (all, screen, horizon) = (LaunchStage.Stretch.all, stage.screen, Self.horizon)
    stage.paper.isHidden = true
    // The sky reaches a little under the sea, or Home would shine through where they meet.
    let halves = [
      (sky, CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: horizon - screen.minY + 1)),
      (sea, CGRect(x: screen.minX, y: horizon, width: screen.width, height: screen.maxY - horizon)),
    ]
    for (half, frame) in halves {
      (half.anchorPoint, half.bounds, half.position) = (.zero, frame, frame.origin)
      half.backgroundColor = stage.colors.paper.cgColor
      stage.sheet.insertSublayer(half, below: stage.words)
    }
    let moon = stage.moon(16)
    stage.fade(moon, all) { $0.part(0.02, 0.12) }
    stage.move(moon, all) { CGPoint(x: 60, y: (horizon - 130 + $0.part(0.06, 0.7).soft * 144).snapped(2)) }
    sky.addSublayer(moon)
    sky.masksToBounds = true

    (air.anchorPoint, air.position) = (.zero, screen.origin)
    air.bounds = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: horizon - screen.minY)
    air.masksToBounds = true
    air.addSublayer(sun)
    stage.top.addSublayer(air)
    let up = { (time: Double) in time.part(0.14, 0.85).out }
    stage.move(sun, all) { CGPoint(x: LaunchPlace.x, y: (horizon + 80 - up($0) * 116).snapped(2)) }
    addSun()
    addSea(up)

    let (letters, wide) = LaunchLetters.cells(of: String(year))
    let number = stage.film(
      columns: wide, rows: 7, cell: CGSize(width: 5, height: 5),
      at: CGPoint(x: (LaunchPlace.x - Double(wide) * 2.5).rounded(), y: horizon + 112), all,
      draw: { for cell in letters { $1.set(cell.column, cell.row, stage.colors.tint) } })
    stage.fade(number, all) { $0.part(0.45, 0.57) }
    stage.words.addSublayer(number)
    let wish = stage.text(
      String(localized: "Happy New Year"), 15, at: LaunchLine(baseline: LaunchPlace.y + 202, block: LaunchPlace.y + 188)
    )
    stage.fade(wish, all) { $0.part(0.55, 0.67) }
    stage.words.addSublayer(wish)
  }

  private mutating func addSun() {
    let planet = stage.planet()
    planet.position = .zero
    stage.turn(planet, .all) { LaunchTurn.face($0) }
    sun.addSublayer(planet)
    for index in 0..<9 {
      let angle = Double.pi * (Double(index) + 0.5) / 9
      for ring in 0..<3 {
        let ray = stage.dot(ring < 2 ? 8 : 4, ring == 0 ? .sand : .band)
        let late = Double(ring) * 0.07
        let alpha = { (time: Double) in time.part(0.6 + late, 0.68 + late) }
        stage.fade(ray, .all, alpha)
        stage.move(ray, .all, stepped: true) { time in
          let far = 92 + Double(ring) * 16 + (time * 2.5).rounded(.down).wrapped(2) * 4
          return CGPoint(x: (cos(angle) * far).snapped(1), y: (-sin(angle) * far).snapped(1))
        }
        sun.addSublayer(ray)
        rays.append((ray, alpha))
      }
    }
  }

  /// The horizon, as wide as the screen, and the sun's light on the water.
  private func addSea(_ up: @escaping (Double) -> Double) {
    let count = max(Int(stage.screen.width / 30), 1)
    for index in -count...count {
      let dot = stage.dot(4, stage.colors.tint)
      dot.position = CGPoint(x: LaunchPlace.x + Double(index) * 15, y: Self.horizon)
      stage.play(dot, "opacity", .all, stepped: true) { time in
        let wide = time.part(0.02, 0.3).out
        return wide > 0 && abs(Double(index)) / Double(count) <= wide ? Float(0.7) : 0
      }
      sea.addSublayer(dot)
    }
    sea.addSublayer(
      stage.film(
        columns: 20, rows: 76, cell: CGSize(width: 8, height: 1), at: CGPoint(x: LaunchPlace.x - 80, y: Self.horizon),
        .all, key: { Int($0 * 6) * 1_000 + Int(up($0) * 500) },
        draw: { time, cells in
          for row in 1..<9 {
            let line = Double(row)
            let alpha = up(time).part(line * 0.06, line * 0.06 + 0.3) * (1 - line * 0.07)
            for column in 0..<20 {
              let beat = LaunchGrain.hash(Double(column - 10), line, (time * 6).rounded(.down))
              guard abs(Double(column) * 8 - 76) < (72 - line * 6) * up(time), beat > 0.34 + line * 0.035 else {
                continue
              }
              for height in 0..<4 {
                cells.set(column, row * 9 + height, row < 3 || beat > 0.75 ? .sand : .band, alpha: alpha)
              }
            }
          }
        }))
  }

  var waiting: LaunchLine { LaunchLine(baseline: LaunchPlace.y + 230, block: LaunchPlace.y + 188) }

  func leave(_ stretch: LaunchStage.Stretch) {
    let (screen, horizon) = (stage.screen, Self.horizon)
    let far = max(screen.maxY - horizon, horizon - screen.minY) + 60
    let eased = { (time: Double) in
      let part = stretch.part(time)
      return part * part * (2 - part)
    }
    let gap = { (time: Double) in (eased(time) * far).snapped(8) }
    stage.move(sky, stretch) { CGPoint(x: screen.minX, y: screen.minY - gap($0)) }
    stage.move(sea, stretch) { CGPoint(x: screen.minX, y: horizon + gap($0)) }
    let words = stage.words.position
    stage.move(stage.words, stretch) { CGPoint(x: words.x, y: words.y + gap($0)) }
    stage.play(air, "bounds.size", stretch) {
      CGSize(width: screen.width, height: horizon - screen.minY + gap($0))
    }
    let height = { (time: Double) in (horizon + 80 - time.part(0.14, 0.85).out * 116).snapped(2) }
    stage.move(sun, stretch) {
      CGPoint(x: LaunchPlace.x, y: height($0) - gap($0) * 1.15 - eased($0) * 40)
    }
    for (ray, alpha) in rays { stage.fade(ray, stretch) { alpha($0) * (1 - stretch.part($0)) } }
  }
}
