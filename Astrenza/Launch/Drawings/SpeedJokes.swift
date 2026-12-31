import CoreGraphics
import Foundation
import QuartzCore

/// A race with light, which takes 1.28 seconds to the moon: how long the app took, and how far light was by then.
@MainActor
final class RaceJoke: LaunchDrawing {
  private static let trip = 1.28
  private static let earth = (x: 106.0, y: LaunchPlace.y + 60)
  private static let moon = (x: 310.0, y: LaunchPlace.y - 116)

  private let stage: LaunchStage
  /// How long the app had been opening when the cover came: the light is as far ahead. Nil: nobody can say.
  private let ahead: Double?
  private let round: Int
  /// Until when the light waits at the moon, or it would turn back before Home opens.
  private let least: Double
  private let digits: [CALayer]

  init(_ stage: LaunchStage, ahead: Double?, least: Double, face: Double, round: Int) {
    (self.stage, self.ahead, self.least, self.round) = (stage, ahead, least, round)
    let (all, scene) = (LaunchStage.Stretch.all, stage.scene)
    digits = ahead == nil ? [] : Self.number(stage)
    let come = { (time: Double) in time.part(0, 0.14) }

    let planet = stage.planet()
    planet.position = CGPoint(x: Self.earth.x, y: Self.earth.y)
    stage.fade(planet, all, come)
    stage.size(planet, all) { come($0).out.mix(4, 6).snapped(1) / 8 }
    stage.turn(planet, all) { LaunchTurn.face($0, from: face) }
    scene.addSublayer(planet)
    let moon = stage.film(
      columns: TurningPlanet.side, rows: TurningPlanet.side, cell: CGSize(width: 2, height: 2),
      at: CGPoint(x: Self.moon.x - 17, y: Self.moon.y - 17), all,
      draw: { SkyMoon.draw(180, isMirrored: false, isDark: stage.colors.isDark, in: &$1) })
    stage.fade(moon, all, come)
    scene.addSublayer(moon)

    let arrival = max(Self.trip - (ahead ?? 0), 0)
    for index in 0...14 {
      let dot = stage.dot(4, stage.colors.tint)
      let part = Double(index) / 14
      dot.position = Self.way(part)
      stage.play(dot, "opacity", all, stepped: true) { [far] time in
        Float(come(time) * (time >= arrival || part <= far(time) ? 0.9 : 0.25))
      }
      scene.addSublayer(dot)
    }
    for index in 0..<8 {
      let dot = stage.dot(4, .band)
      let angle = Double(index) / 8 * 2 * .pi
      // Only where it is seen to arrive: after a slow start it was at the moon before the cover came.
      let left = { (time: Double) in arrival == 0 || time < arrival ? 0 : (time - arrival).part(0.2, 0) }
      stage.fade(dot, all, left)
      stage.move(dot, all) { time in
        let away = 26 + (1 - left(time)) * 12
        return CGPoint(x: Self.moon.x + cos(angle) * away, y: Self.moon.y + sin(angle) * away)
      }
      scene.addSublayer(dot)
    }
    addLight()
    for (index, digit) in digits.enumerated() {
      stage.fade(digit, all) { $0.part(0.04, 0.12) }
      if index != 1 { count(digit, index) }
    }
  }

  /// How far the light is on its way, 0 to 1.
  private func far(_ time: Double) -> Double {
    let trips = (time + (ahead ?? 0)) / Self.trip
    guard trips >= 1 else { return max(trips, 0) }
    let since = max(time - max(least, Self.trip - (ahead ?? 0)), 0) / Self.trip
    return abs(1 - since.wrapped(2))
  }

  private static func way(_ part: Double) -> CGPoint {
    let (across, down) = (moon.x - earth.x, moon.y - earth.y)
    let length = hypot(across, down)
    let at = 62 + (length - 88) * part
    return CGPoint(x: (earth.x + across / length * at).snapped(2), y: (earth.y + down / length * at).snapped(2))
  }

  private func addLight() {
    let all = LaunchStage.Stretch.all
    let come = { (time: Double) in time.part(0, 0.14) }
    for index in (1...5).reversed() {
      let dot = stage.dot(index < 3 ? 8 : 4, index < 3 ? .sand : .band)
      stage.fade(dot, all) { come($0) * (1 - Double(index) * 0.13) }
      stage.move(dot, all, stepped: true) { [far] in Self.way(far(max($0 - Double(index) * 0.045, 0))) }
      stage.scene.addSublayer(dot)
    }
    let light = CALayer()
    let parts: [([CGRect], LaunchColor)] = [
      (
        [
          CGRect(x: -10, y: -2, width: 20, height: 4), CGRect(x: -2, y: -10, width: 4, height: 20),
          CGRect(x: -6, y: -6, width: 12, height: 12),
        ], .band
      ),
      ([CGRect(x: -2, y: -6, width: 4, height: 12), CGRect(x: -6, y: -2, width: 12, height: 4)], .sand),
      ([CGRect(x: -2, y: -2, width: 4, height: 4)], .cloud),
    ]
    for (rects, color) in parts { light.addSublayer(stage.shape(rects, color)) }
    stage.fade(light, all, come)
    stage.move(light, all, stepped: true) { [far] in Self.way(far($0)) }
    stage.scene.addSublayer(light)
  }

  // MARK: - The number

  /// "0.00" in cells, and its unit in letters.
  private static func number(_ stage: LaunchStage) -> [CALayer] {
    let y = LaunchPlace.y + 156
    let start = LaunchPlace.x - 11 - 40
    var (figures, point) = (LaunchCells(columns: 5, rows: 7), LaunchCells(columns: 2, rows: 7))
    for figure in 0...9 {
      _ = figures.add { cells in
        for cell in LaunchLetters.cells(of: "\(figure)").cells { cells.set(cell.column, cell.row, stage.colors.ink) }
      }
    }
    _ = point.add { cells in
      for cell in LaunchLetters.cells(of: ".").cells { cells.set(cell.column, cell.row, stage.colors.ink) }
    }
    let pictures = (figures.picture, point.picture)
    let digits = [0, 1, 2, 3].map { index -> CALayer in
      let isPoint = index == 1
      let size = CGSize(width: isPoint ? 8 : 20, height: 28)
      let digit = stage.picture(isPoint ? pictures.1 : pictures.0, size: size)
      digit.position = CGPoint(x: start + [0, 24, 36, 60][index] + Double(size.width) / 2, y: y + 14)
      stage.words.addSublayer(digit)
      return digit
    }
    let unit = stage.text(
      String(
        localized: "launch.seconds", defaultValue: "s",
        comment: "Behind a large number on the start screen, as in 0.21 s"), 19,
      isBold: true, stage.colors.ink, at: LaunchLine(baseline: y + 27, block: y + 27))
    unit.position.x = start + 87 + unit.bounds.width / 2
    stage.words.addSublayer(unit)
    return digits + [unit]
  }

  private static func part(_ digit: Int) -> CGRect { CGRect(x: 0, y: CGFloat(digit) / 10, width: 1, height: 0.1) }

  private static func digit(_ index: Int, of seconds: Double) -> Int {
    let hundredths = min(Int((seconds * 100).rounded(.up)), 999)
    return [hundredths / 100, 0, hundredths / 10 % 10, hundredths % 10][index]
  }

  private func count(_ digit: CALayer, _ index: Int) {
    guard index < 4, let ahead else { return }
    stage.play(digit, "contentsRect", .all, stepped: true) { Self.part(Self.digit(index, of: $0 + ahead)) }
  }

  func homeStands(at time: Double, after seconds: Double?) {
    guard let ahead, let seconds else { return }
    for index in [0, 2, 3] {
      digits[index].removeAnimation(forKey: "contentsRect")
      digits[index].contentsRect = Self.part(Self.digit(index, of: seconds))
    }
    let from = LaunchStage.Stretch(start: time, length: 0.2)
    // Where the light was then.
    if seconds < Self.trip {
      let place = Self.way(far(min(time, seconds - ahead)))
      let (across, down) = (Self.moon.x - Self.earth.x, Self.moon.y - Self.earth.y)
      let length = hypot(across, down)
      for index in -3...3 {
        let dot = stage.dot(4, stage.colors.ink)
        let away = Double(index) * 4
        dot.position = CGPoint(
          x: (place.x - down / length * away).snapped(1), y: (place.y + across / length * away).snapped(1))
        stage.show(dot, from) { Double(abs(index)) <= ($0 - time).part(0, 0.1).out * 3 }
        stage.scene.addSublayer(dot)
      }
    }
    guard seconds <= LaunchJoke.race.fast else { return }
    let words =
      round.isMultiple(of: 2)
      ? String(localized: "Ready. Light was still on its way to the moon.")
      : String(localized: "Ready. The rest is for show.")
    let text = stage.text(words, 15, at: LaunchLine(baseline: LaunchPlace.y + 216, block: LaunchPlace.y + 202))
    stage.fade(text, from) { ($0 - time).part(0.04, 0.14) }
    stage.words.addSublayer(text)
  }

  var waiting: LaunchLine { LaunchLine(baseline: LaunchPlace.y + 216, block: LaunchPlace.y + 202) }

  /// From where the light is.
  func leave(_ stretch: LaunchStage.Stretch) {
    let far = far(stretch.start)
    let light = Self.way(far)
    let place = far >= 1 ? CGPoint(x: Self.moon.x, y: Self.moon.y) : light
    stage.hole(stretch, around: place)
  }
}

extension LaunchStage {
  /// A round hole that grows until nothing is left.
  func hole(_ stretch: Stretch, around place: CGPoint) {
    let far = hypot(
      max(place.x - screen.minX, screen.maxX - place.x), max(place.y - screen.minY, screen.maxY - place.y))
    open(root, stretch) { part in
      let radius = part * part * far * 1.33 + 10
      return { pow($0.x - place.x, 2) + pow($0.y - place.y, 2) < radius * radius }
    }
  }
}

/// The planet was so fast that it went past, and comes rolling back.
@MainActor
struct OverJoke: LaunchDrawing {
  private static let speed = 620 / 0.17
  private let stage: LaunchStage
  private let whole = CALayer()
  private let planet: CALayer
  private let face: (Double) -> Double

  init(_ stage: LaunchStage) {
    self.stage = stage
    let (all, screen) = (LaunchStage.Stretch.all, stage.screen)
    // Everything that rolls out again in the end.
    (whole.frame, whole.bounds) = (screen, screen)
    let dash = { (time: Double) in screen.minX - 100 + Self.speed * max(time - 0.02, 0) }
    let place = { (time: Double) -> Double in
      guard time >= 0.4 else { return min(dash(time), screen.maxX + 700) }
      let back = time.part(0.4, 0.8)
      let rock = -14 * sin(.pi * time.part(0.8, 0.98))
      return ((1 - (1 - back) * (1 - back * 0.55)).mix(screen.maxX + 90, LaunchPlace.x) + rock).snapped(2)
    }
    face = { place($0) / 12.6 + ($0 > 0.8 ? ($0 - 0.8) / 4 * 34 : 0) }

    let streaks = Self.streaks(stage)
    stage.scene.addSublayer(streaks)
    let wide = Double(streaks.bounds.width)
    stage.move(streaks, all) { CGPoint(x: min(dash($0), screen.maxX + 540) - wide / 2, y: LaunchPlace.y) }
    stage.scene.addSublayer(whole)

    planet = stage.planet()
    planet.zPosition = LaunchSystem.Depth.body
    stage.move(planet, all) { CGPoint(x: place($0), y: LaunchPlace.y) }
    stage.turn(planet, all, face)
    whole.addSublayer(planet)

    let system = LaunchSystem(stage, in: whole)
    system.light(all) { time, _ in 0.45 * time.part(0.76, 0.9) }
    let seat = 0.5
    let leap = { (time: Double) in time.part(0.54, 0.8) }
    system.go(all) { leap($0) >= 1 ? (seat + LaunchOrbit.lap(max($0 - 0.86, 0))).wrapped(1) : nil }

    let hop = { (time: Double) in
      time > 0.36 && time < 0.48 ? -(sin((time - 0.36) / 0.12 * .pi) * 3).snapped(1) * 4 : 0
    }
    let (moon, land) = (stage.moon(), system.orbit.place(seat))
    moon.zPosition = 4
    whole.addSublayer(moon)
    stage.show(moon, all) { $0 > 0.14 && leap($0) < 1 }
    stage.move(moon, all) { time in
      let part = leap(time).soft
      let waits = time.part(0.14, 0.34).out.mix(screen.minX - 20, LaunchPlace.x)
      return CGPoint(
        x: part.mix(waits, LaunchPlace.x + land.x).snapped(2),
        y: (LaunchPlace.y + hop(time) + land.y * part - sin(part * .pi) * 128).snapped(2))
    }
    let wonder = stage.shape(
      [CGRect(x: -4, y: -56, width: 8, height: 20), CGRect(x: -4, y: -32, width: 8, height: 8)], stage.colors.tint)
    stage.scene.addSublayer(wonder)
    stage.fade(wonder, all) { $0 > 0.36 ? 1 - $0.part(0.56, 0.62) : 0 }
    stage.move(wonder, all) { CGPoint(x: LaunchPlace.x, y: LaunchPlace.y + hop($0)) }
  }

  /// What the planet leaves behind it; its right end is where the planet's middle is.
  private static func streaks(_ stage: LaunchStage) -> CALayer {
    let (columns, rows) = (130, TurningPlanet.rows)
    return stage.film(
      columns: columns, rows: rows.count, cell: CGSize(width: 4, height: 8), at: .zero, .all,
      draw: { _, cells in
        for (row, line) in rows.enumerated() {
          let length = 200 + LaunchGrain.hash(Double(row), 3) * 230
          let band = Array("bsbsscbsbsscbssbs")[row]
          let color: LaunchColor = band == "b" ? .band : band == "s" ? .sand : .cloud
          for away in stride(from: 0.0, to: length, by: 16)
          where LaunchGrain.hash(Double(row), away) > away / length * 0.95 - 0.1 {
            let right = columns - line.cells.count - Int(away) / 4
            for column in (right - 4)..<right { cells.set(column, row, color, alpha: 1 - away / length * 0.6) }
          }
        }
      })
  }

  func homeStands(at time: Double, after seconds: Double?) {
    guard let seconds, seconds <= LaunchJoke.over.fast else { return }
    let start = max(time, 0.4)
    let stretch = LaunchStage.Stretch(start: time, length: start - time + 0.1)
    let block = LaunchPlace.y + 108
    let ready = seconds.formatted(.launchSeconds)
    for text in [
      stage.text(
        String(localized: "Overshot."), 19, isBold: true, stage.colors.ink,
        at: LaunchLine(baseline: LaunchPlace.y + 126, block: block)),
      stage.text(
        String(localized: "Ready in \(ready) s"), 15, at: LaunchLine(baseline: LaunchPlace.y + 152, block: block)),
    ] {
      stage.fade(text, stretch) { ($0 - start).part(0, 0.1) }
      stage.words.addSublayer(text)
    }
  }

  /// It rolls on to the right, and takes the screen along.
  func leave(_ stretch: LaunchStage.Stretch) {
    let screen = stage.screen
    let rolled = { (time: Double) in pow(stretch.part(time), 2) * (screen.maxX - LaunchPlace.x + 145) }
    stage.move(whole, stretch) { CGPoint(x: screen.midX + rolled($0), y: screen.midY) }
    stage.turn(planet, stretch) { face($0) + rolled($0) / 12.6 }
    stage.open(stage.sheet, stretch) { part in
      let roll = LaunchPlace.x + part * part * (screen.maxX - LaunchPlace.x + 145)
      let edge = screen.minX + (roll - 20 - screen.minX) * min(part * 2.2, 1)
      return { $0.x + 4 <= edge - LaunchGrain.hash(Double($0.row) * 8, 7) * 40 }
    }
  }
}

extension FormatStyle where Self == FloatingPointFormatStyle<Double> {
  /// Seconds as a start says them: with hundredths, and never fewer than it took.
  static var launchSeconds: Self { Self().precision(.fractionLength(2)).rounded(rule: .up) }
}
