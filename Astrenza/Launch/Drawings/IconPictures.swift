import CoreGraphics
import Foundation

/// The app's icons in cells of the planet's size, around the planet's place: what the start shows to who chose one.
struct LaunchIcon {
  struct Cell {
    /// From the middle to the cell's corner, in cells.
    let x: Double
    let y: Double
    let color: LaunchColor
    var alpha = 1.0
  }

  /// A cell of a ring, with its place on the way round.
  struct RingCell {
    let cell: Cell
    let turn: Double
    let isBehind: Bool
  }

  /// The icon at a moment.
  let cells: (_ time: Double) -> [Cell]
  /// How often a second it looks different at most; 0: it stands still.
  var rate = 0.0
  var ring: [RingCell] = []
  /// The moon's way: round the ring, where there is one.
  var orbit = LaunchOrbit()

  /// `face`: the one the planet shows first.
  static func picture(of icon: AppIcon, isDark: Bool, face: Double) -> LaunchIcon {
    switch icon {
    case .pixelPlanet: planet(face: face)
    case .stripedPlanet: striped(face: face)
    case .ringedLetter: letter(isDark: isDark)
    case .comet: comet
    case .sunrise: sunrise
    case .speechBubble: bubble
    }
  }

  // MARK: - The icons

  private static func planet(face: Double) -> LaunchIcon {
    var ring: [RingCell] = []
    for (row, line) in mint.enumerated() {
      for (column, sign) in line.enumerated() where sign != "." {
        let (x, y, tilt) = (Double(column) - 16, Double(row) - 6, -22 * Double.pi / 180)
        let (along, down) = (x * cos(tilt) + y * sin(tilt), y * cos(tilt) - x * sin(tilt))
        ring.append(
          RingCell(
            cell: Cell(x: x - 0.5, y: y - 0.5, color: LaunchColor(sign == "#" ? 0xAEF3E2 : 0x4FBDB8)),
            turn: turn(down / 4, along / 12), isBehind: down < 0))
      }
    }
    return LaunchIcon(
      cells: { time in
        LaunchGlobe.cells(face: Int(LaunchTurn.face(time, from: face))).map {
          Cell(x: Double($0.column) - 8.5, y: Double($0.row) - 8.5, color: $0.color)
        }
      }, rate: 60, ring: ring, orbit: around(90, 26, -21))
  }

  private static func striped(face: Double) -> LaunchIcon {
    let bands = [(0.2, 8.6, -2.3, 0.9), (0.6, 5, 0.9, 0.9), (-7, 3.4, 4.6, 0.85), (-3.4, 4.6, -5.6, 0.75)]
    let ground: [LaunchColor] = [0xFFA94F, 0xFB8A55, 0xF7705A, 0xE45C70, 0xCF4A86].map(LaunchColor.init)
    let tilt = -14 * Double.pi / 180
    return LaunchIcon(
      cells: { time in
        let step = LaunchTurn.face(time, from: face)
        return globe { x, y in
          let (along, down) = (x * cos(tilt) + y * sin(tilt), y * cos(tilt) - x * sin(tilt))
          var place = (along - step + 8.5).wrapped(34) - 8.5
          if place > 8.5 { place = 17 - place }
          let isBand = bands.contains { place > $0.0 && place < $0.1 && abs(down - $0.2) < $0.3 }
          if isBand || hypot(place + 3.5, down + 0.6) < 2.4 {
            return LaunchColor(hypot(x, y) > 7.6 ? 0xFFDDB8 : 0xFFF3E2)
          }
          return ground[min(max(Int((y + 8.6) / 3.5), 0), 4)]
        }
      }, rate: 60)
  }

  private static func letter(isDark: Bool) -> LaunchIcon {
    let ink: [LaunchColor] = (isDark ? [0xE9EDFF, 0xBCC7FF, 0x8FA0FF] : [0x7F9BFF, 0x5E6DE2, 0x3D3FC4])
      .map(LaunchColor.init)
    let cells = signs(of: bigLetter).map { Cell(x: $0.x - 12, y: $0.y - 9, color: ink[Int($0.y) / 6]) }
    return LaunchIcon(
      cells: { _ in cells }, ring: ring(outer: (10.6, 3.9), inner: (8.6, 2.1), tilt: -15, down: 1.5),
      orbit: around(78, 24, -15))
  }

  private static var comet: LaunchIcon {
    let tail = [((-3.5, 1.5), (4.0, -6.0), 1.15), ((-1, 4), (8, -5), 1.35), ((1.5, 6.5), (6.5, 1.5), 1.15)]
    let head: [LaunchColor] = [0xFFF08C, 0xFFD062, 0xFFAB45].map(LaunchColor.init)
    /// Each of its cells: nil where it is the head, else where on which part of the tail.
    let places = painted { x, y -> (part: Int, along: Double)? in
      if hypot(x + 4, y - 4) <= 4.9 { return (-1, 0) }
      for (index, streak) in tail.enumerated() {
        let (across, down) = (streak.1.0 - streak.0.0, streak.1.1 - streak.0.1)
        let along = (((x - streak.0.0) * across + (y - streak.0.1) * down) / (across * across + down * down)).unit
        let away = hypot(x - streak.0.0 - across * along, y - streak.0.1 - down * along)
        if away <= streak.2 { return (index, along) }
      }
      return nil
    }
    return LaunchIcon(
      cells: { time in
        places.map { cell in
          let (x, y, place) = (cell.x, cell.y, cell.value)
          guard place.part >= 0 else {
            let shade = ((x + 0.5) * 0.45 + y + 0.5 + 1.3) / 3
            return Cell(x: x, y: y, color: head[min(max(Int(shade.rounded(.down)), 0), 2)])
          }
          let flow = (place.along * 3 - time * 2.4 + Double(place.part) * 0.37).wrapped(1)
          return Cell(
            x: x, y: y, color: LaunchColor(flow < 0.3 ? 0x3FD6C8 : 0x2B9FCB),
            alpha: 1 - (place.along * 4).rounded(.down) * 0.22)
        }
      }, rate: 30)
  }

  private static var bubble: LaunchIcon {
    let ink: [LaunchColor] = [0xA98BFF, 0x8A68EE, 0x6F4EDD, 0x5636CF].map(LaunchColor.init)
    let cells = painted { x, y -> LaunchColor? in
      let isTip = y > 4 && y < 9 && x > (y > 7 ? -6 : -5) && x < 1.6 - (y - 5) * 1.7
      return hypot(x - 0.5, y + 1) <= 7.1 || isTip ? ink[min(max(Int((y + 8) / 3.8), 0), 3)] : nil
    }.map { Cell(x: $0.x, y: $0.y, color: $0.value) }
    return LaunchIcon(
      cells: { _ in cells }, ring: ring(outer: (11, 3.5), inner: (9, 1.7), tilt: -17, down: -1),
      orbit: around(80, 21, -17))
  }

  private static var sunrise: LaunchIcon {
    let colors: [Character: UInt32] = [
      "P": 0x3B3591, "Q": 0x66508F, "R": 0xA86E8D, "S": 0xE08F82, "w": 0xFFE3C6, "x": 0xFFB79A, "y": 0xFFF3B8,
      "o": 0xFFD27D, "g": 0x4D388C, "h": 0x38276F, "i": 0x281A55,
    ]
    let cells = signs(of: dawn).map {
      Cell(x: $0.x - 8.5, y: $0.y - 8.5, color: LaunchColor(colors[$0.value] ?? 0))
    }
    return LaunchIcon(cells: { _ in cells })
  }

  // MARK: - Parts

  private static func around(_ width: Double, _ height: Double, _ tilt: Double) -> LaunchOrbit {
    LaunchOrbit(width: width, height: height, tilt: tilt * .pi / 180)
  }

  /// Where on the way round a place is that lies `down` below the ring's long axis and `along` it.
  private static func turn(_ down: Double, _ along: Double) -> Double {
    ((.pi - atan2(down, along)) / (2 * .pi)).wrapped(1)
  }

  /// Cells with the outline of the app's planet; `color` is asked for the middle of each.
  private static func globe(_ color: (_ x: Double, _ y: Double) -> LaunchColor) -> [Cell] {
    TurningPlanet.rows.enumerated().flatMap { line, row in
      row.cells.indices.map { column in
        let (x, y) = (Double(column) - Double(row.cells.count - 1) / 2, Double(line) - 8)
        return Cell(x: x - 0.5, y: y - 0.5, color: color(x, y))
      }
    }
  }

  private struct Painted<Value> {
    let x: Double
    let y: Double
    let value: Value
  }

  /// What stands in the cells around the middle; `value` is asked for the middle of each.
  private static func painted<Value>(_ value: (_ x: Double, _ y: Double) -> Value?) -> [Painted<Value>] {
    (-14..<14).flatMap { row in
      (-14..<14).compactMap { column in
        value(Double(column) + 0.5, Double(row) + 0.5).map { Painted(x: Double(column), y: Double(row), value: $0) }
      }
    }
  }

  private static func ring(
    outer: (Double, Double), inner: (Double, Double), tilt: Double, down shift: Double
  ) -> [RingCell] {
    let tilt = tilt * .pi / 180
    return painted { x, y -> (Double, Double)? in
      let (along, down) = (x * cos(tilt) + (y - shift) * sin(tilt), (y - shift) * cos(tilt) - x * sin(tilt))
      guard hypot(along / outer.0, down / outer.1) <= 1, hypot(along / inner.0, down / inner.1) > 1 else { return nil }
      return (along, down)
    }.map { cell in
      let (along, down) = cell.value
      return RingCell(
        cell: Cell(x: cell.x, y: cell.y, color: LaunchColor(down > 0 ? 0xFF9147 : 0xF2A44E)),
        turn: turn(down / outer.1, along / outer.0), isBehind: down < 0)
    }
  }

  private static func signs(of rows: [String]) -> [Painted<Character>] {
    rows.enumerated().flatMap { row, line in
      line.enumerated().compactMap { column, sign in
        sign == "." ? nil : Painted(x: Double(column), y: Double(row), value: sign)
      }
    }
  }

  private static let bigLetter = [
    "...........##...........", "..........####..........", "..........####..........", ".........######.........",
    ".........######.........", "........########........", "........########........", "........###..###........",
    ".......####..####.......", ".......####..####.......", "......####....####......", "......####....####......",
    ".....####......####.....", ".....####......####.....", ".....####......####.....", "....####........####....",
    "....####........####....", ".....##..........##.....",
  ]
  private static let mint = [
    "......................+#####", ".......................+++###", "..........................###",
    "..........................##+", ".........................##+", "........................##+",
    ".......#..............###+", "......##............###++", ".....##+..........###++", "....###.........###++",
    "....###.....####+++", "....+########+++", ".....++++++++",
  ]
  private static let dawn = [
    "......PPPPP......", "....PPPPPPPPP....", "...PPPPPPPPPPP...", "..PPPwwwwwwwPPP..", ".PPwwwwwwwwwwwPP.",
    ".PwwwQQQQQQQwwwP.", "PQwwQQxxxxxQQwwQP", "QwwQQxxxxxxxQQwwQ", "QwwQxxRRRRRxxQwwQ", "RwwRxxRRyyyyxRwwR",
    "RwwRxRRyyyyyyRwwR", ".wwSggggoooooSww.", ".gggggggggooggSS.", "..hhhhhhhhhhhhh..", "...hhhhhhhhhhh...",
    "....iiiiiiiii....", "......iiiii......",
  ]
}

/// The icon the user chose for the app comes first, then its ring or an orbit, then the name.
@MainActor
struct IconStart {
  let parts: LaunchParts

  init(_ stage: LaunchStage, intro: Double, face: Double, icon: AppIcon) {
    let (all, coming) = (LaunchStage.Stretch.all, LaunchStage.Stretch.intro(intro))
    let picture = LaunchIcon.picture(of: icon, isDark: stage.colors.isDark, face: face)
    let turned = { (time: Double) in ((time - intro * 0.2) / (intro * 0.55)).soft }
    let grown = { (time: Double) in (time / (intro * 0.34)).out * 15 }
    let frame = { (time: Double, end: Double, rate: Double) in
      time < end ? Int(time * 60) : 1_000 + Int((time - end) * rate)
    }
    /// The drawing goes 18 cells to every side; on half cells where the planet is, which is an odd number of them wide.
    let shift = picture.cells(0).first.map { $0.x - $0.x.rounded(.down) } ?? 0
    let origin = CGPoint(x: LaunchPlace.x + (shift - 18) * 8, y: LaunchPlace.y + (shift - 18) * 8)
    let film = { (depth: CGFloat, end: Double, rate: Double, cells: @escaping (Double) -> [LaunchIcon.Cell]) in
      let layer = stage.film(
        columns: 36, rows: 36, at: origin, all, key: { frame($0, end, rate) },
        draw: { time, film in
          for cell in cells(time) {
            film.set(Int(cell.x - shift) + 18, Int(cell.y - shift) + 18, cell.color, alpha: cell.alpha)
          }
        })
      // Around the middle, for the openings.
      layer.anchorPoint = CGPoint(x: 0.5 - shift / 36, y: 0.5 - shift / 36)
      (layer.position, layer.zPosition) = (LaunchPlace.middle, depth)
      stage.scene.addSublayer(layer)
      return layer
    }
    var body = [
      film(LaunchSystem.Depth.body, intro * 0.34, picture.rate) { time in
        let grown = grown(time)
        return picture.cells(time).filter {
          let (x, y) = ($0.x + 0.5, $0.y + 0.5)
          return hypot(x, y) + LaunchGrain.fine(x + 20, y + 20) * 2.4 < grown
        }
      }
    ]
    for isBehind in [true, false] where !picture.ring.isEmpty {
      body.append(
        film(isBehind ? 0.5 : LaunchSystem.Depth.before, intro * 0.75, 0) { time in
          picture.ring.filter { $0.isBehind == isBehind && $0.turn <= turned(time) }.map(\.cell)
        })
    }

    let system = LaunchSystem(stage, in: stage.scene, orbit: picture.orbit)
    // A ring is orbit enough: the dots come only with the opening.
    let light = picture.ring.isEmpty ? 0.45 : 0
    system.light(coming) { time, turn in turn < turned(time) ? light : 0 }
    let turn = { (time: Double) in
      let part = turned(time)
      return part >= 1 ? LaunchOrbit.lap(time - intro * 0.75) : part
    }
    system.go(all) { turned($0) > 0 ? turn($0) : nil }

    Self.addName(to: stage, intro: intro)
    parts = LaunchParts(body: body, system: system, light: light, turn: turn)
  }

  private static func addName(to stage: LaunchStage, intro: Double) {
    let coming = LaunchStage.Stretch.intro(intro)
    for (index, letter) in LaunchLetters.name.enumerated() {
      let layer = stage.shape(letter.rects, stage.colors.tint)
      stage.words.addSublayer(layer)
      // From the middle to both sides.
      let since = { (time: Double) in
        (time - intro * (0.42 + 0.11 * (abs(Double(index) - 3.5) - 0.5))) / (intro * 0.22)
      }
      stage.fade(layer, coming) { since($0) * 2 }
      stage.move(layer, coming, stepped: true) {
        CGPoint(x: LaunchPlace.x, y: LaunchPlace.name + ((1 - since($0).out) * 4).snapped(1) * 4)
      }
    }
  }
}
