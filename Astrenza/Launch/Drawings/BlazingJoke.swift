import CoreGraphics
import Foundation
import QuartzCore

/// The planet comes down as a ball of fire and stands still at once. In the end the screen burns down to Home.
@MainActor
struct BlazingJoke: LaunchDrawing {
  /// Where it comes from.
  private nonisolated static let from = (x: 0.62, y: -0.785)
  private let stage: LaunchStage
  /// The number it says is of the last start, and not of one that goes on now.
  private let isPlayed: Bool

  /// How far away it is, and how it leans, at one moment.
  private struct Flight {
    let x: Double
    let y: Double
    /// Against the way of the flames, which stand up at the end.
    let flame: (x: Double, y: Double)
    let length: Double
    let width: Double

    init(_ time: Double, from start: Double) {
      let away = (1 - time.part(0.02, 0.32).out) * start
      // It goes a little too far.
      let jolt = sin(.pi * time.part(0.28, 0.46)) * 14
      x = (LaunchPlace.x + BlazingJoke.from.x * (away - jolt)).snapped(2)
      y = (LaunchPlace.y + BlazingJoke.from.y * (away - jolt)).snapped(2)
      let lean = time.part(0.25, 0.5).soft
      flame = (lean.mix(BlazingJoke.from.x, 0), lean.mix(BlazingJoke.from.y, -1))
      length = 440 * pow(1 - time.part(0.12, 0.72), 1.6) + 110 * (1 - time.part(0.5, 0.85))
      width = lean.mix(66, 44)
    }
  }

  init(_ stage: LaunchStage, isPlayed: Bool) {
    (self.stage, self.isPlayed) = (stage, isPlayed)
    let (all, scene) = (LaunchStage.Stretch.all, stage.scene)
    // Off the screen at first, however high that is.
    let start = max(640, (LaunchPlace.y - stage.screen.minY + 90) / -Self.from.y)
    let flight = { (time: Double) in Flight(time, from: start) }

    let grid = LaunchGrid(stage.screen)
    let rows = grid.rows.lowerBound..<Int(LaunchPlace.y + 96) / 8
    let flames = stage.film(
      columns: grid.columns.count, rows: rows.count,
      at: CGPoint(x: Double(grid.columns.lowerBound) * 8, y: Double(rows.lowerBound) * 8),
      LaunchStage.Stretch(start: 0, length: 0.9), key: { Int(($0 * 60).rounded()) },
      draw: { time, cells in
        Self.flames(flight(time), time, columns: grid.columns, rows: rows) { column, row, color in
          cells.set(column - grid.columns.lowerBound, row - rows.lowerBound, color)
        }
      })
    scene.addSublayer(flames)

    let planet = stage.planet()
    planet.zPosition = LaunchSystem.Depth.body
    stage.move(planet, all) { CGPoint(x: flight($0).x, y: flight($0).y) }
    stage.turn(planet, all) { LaunchTurn.face($0) + 20 * $0.part(0, 0.5).out }
    scene.addSublayer(planet)

    let system = LaunchSystem(stage, in: scene)
    system.light(all) { time, _ in 0.45 * time.part(0.36, 0.56) }
    let seat = 0.56
    system.go(all) { $0 < 0.62 ? nil : (seat + LaunchOrbit.lap($0 - 0.62)).wrapped(1) }
    // The moon follows with a short tail.
    let land = system.orbit.place(seat).point
    for index in 0...6 {
      let layer = index == 0 ? stage.moon() : stage.dot(index < 4 ? 8 : 4, index < 3 ? .sand : .band)
      layer.zPosition = CGFloat(10 - index)
      stage.play(layer, "opacity", all, stepped: true) {
        $0 > 0.34 && $0 < 0.62 ? Float(1 - Double(index) / 8) : 0
      }
      stage.move(layer, all) { time in
        let part = time.part(0.34, 0.62).out
        let away = (1 - part) * 560 + Double(index) * 14 * (1.2 - part)
        return CGPoint(x: land.x + Self.from.x * away, y: land.y + Self.from.y * away)
      }
      scene.addSublayer(layer)
    }
  }

  /// Flames in cells, away from the planet and hotter near it.
  private static func flames(
    _ flight: Flight, _ time: Double, columns: Range<Int>, rows: Range<Int>, set: (Int, Int, LaunchColor) -> Void
  ) {
    guard flight.length > 12 else { return }
    let (long, beat) = (40 + flight.length, (time * 24).rounded(.down) / 24)
    for row in rows {
      for column in columns {
        let (x, y) = (Double(column) * 8 + 4 - flight.x, Double(row) * 8 + 4 - flight.y)
        let along = x * flight.flame.x + y * flight.flame.y
        guard along >= -20, along <= long else { continue }
        let across = abs(y * flight.flame.x - x * flight.flame.y)
        guard across < flight.width * 1.52 else { continue }
        let noise = LaunchGrain.rough(along / 30 - beat * 16, (y * flight.flame.x - x * flight.flame.y) / 20 + 9)
        let part = (along / long).unit
        let edge = flight.width * 1.12 * pow(1 - part, 0.7) * (0.5 + 0.85 * noise)
        guard across <= edge else { continue }
        let heat = 1.05 - part * 0.95 - across / edge * 0.4 + (noise - 0.5) * 0.4
        set(column, row, heat > 0.74 ? .cloud : heat > 0.46 ? .sand : heat > 0.16 ? .band : .sandShade)
      }
    }
  }

  func homeStands(at time: Double, after seconds: Double?) {
    guard let seconds, seconds <= LaunchJoke.blazing.fast else { return }
    let start = max(time, 0.36)
    let stretch = LaunchStage.Stretch(start: time, length: start - time + 0.3)
    let isDark = stage.colors.isDark
    let (letters, width) = LaunchLetters.cells(of: "blazing fast™")
    let slogan = stage.film(
      columns: width, rows: 9, cell: CGSize(width: 4, height: 4),
      at: CGPoint(x: LaunchPlace.x + 10 - Double(width) * 2, y: LaunchPlace.y + 116), stretch,
      key: { Int((($0 - start) / 0.16).unit * Double(width)) },
      draw: { time, cells in
        for cell in letters where Double(cell.column) <= (time - start) / 0.16 * Double(width) {
          let color: LaunchColor =
            cell.row < 2
            ? (isDark ? .cloud : .band)
            : cell.row < 5 ? (isDark ? .sand : LaunchColor(0xDC4F80)) : (isDark ? .band : .bandShade)
          cells.set(cell.column, cell.row, color)
        }
      })
    stage.show(slogan, stretch) { $0 >= start }
    stage.words.addSublayer(slogan)
    let number = seconds.formatted(.launchSeconds)
    let note = stage.text(
      isPlayed
        ? String(localized: "*Not a slogan. \(number) s, measured at the last start.")
        : String(localized: "*Not a slogan. \(number) s, measured just now."),
      13, at: LaunchLine(baseline: LaunchPlace.y + 184, block: LaunchPlace.y + 172))
    stage.fade(note, stretch) { ($0 - start).part(0.16, 0.28) }
    stage.words.addSublayer(note)
  }

  /// From below, as paper burns.
  func leave(_ stretch: LaunchStage.Stretch) {
    let screen = stage.screen
    /// Where the fire is at a column, from the top of the screen.
    let edge = { (part: Double, x: Double) -> Double in
      let front = screen.maxY + 10 - pow(part, 1.35) * (screen.height + 210)
      let tongue =
        LaunchGrain.rough(x / 46, part * 5) * 120
        + LaunchGrain.rough(x / 13 + 40, (stretch.start + part * stretch.length) * 14) * 34
      return (front + tongue).snapped(8)
    }
    let burnt = stage.grid(stretch) { part, grid, cells in
      for column in grid.columns {
        let edge = edge(part, Double(column) * 8 - 1)
        for row in grid.rows where Double(row) * 8 < edge {
          cells.set(column - grid.columns.lowerBound, row - grid.rows.lowerBound, .cloud)
        }
      }
    }
    stage.root.mask = burnt
    let fire = stage.grid(stretch) { part, grid, cells in
      let beat = ((stretch.start + part * stretch.length) * 14).rounded(.down)
      for column in grid.columns {
        let x = Double(column) * 8 - 1
        var row = Int(edge(part, x) / 8)
        func burn(_ rows: Int, _ color: LaunchColor) {
          for _ in 0..<rows {
            row -= 1
            cells.set(column - grid.columns.lowerBound, row - grid.rows.lowerBound, color)
          }
        }
        burn(1, .cloud)
        burn(2, .sand)
        burn(LaunchGrain.hash(x) > 0.5 ? 3 : 2, .band)
        burn(1, .bandShade)
        // Sparks over it.
        guard LaunchGrain.hash(x, beat) > 0.86 else { continue }
        let spark = row - 2 - Int(LaunchGrain.hash(x, 9) * 5)
        cells.set(
          column - grid.columns.lowerBound, spark - grid.rows.lowerBound, LaunchGrain.hash(x, 5) > 0.5 ? .sand : .band)
      }
    }
    stage.top.addSublayer(fire)
  }
}
