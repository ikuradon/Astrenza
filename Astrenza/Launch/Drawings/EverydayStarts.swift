import CoreGraphics
import QuartzCore

/// A ray of light passes once, and lights the planet and the name.
@MainActor
struct LightStart {
  let parts: LaunchParts

  /// `intro`: how long planet and name take to come together. `face`: the one the planet shows first.
  init(_ stage: LaunchStage, intro: Double, face: Double) {
    let (all, coming, colors) = (LaunchStage.Stretch.all, LaunchStage.Stretch.intro(intro), stage.colors)
    /// How long ago the light passed, in points of its way.
    func age(_ x: Double, _ y: Double, _ time: Double) -> Double {
      let part = (time / intro).unit
      let edge = 70 + (part * 0.6 + part.soft * 0.4) * 428
      let grain = LaunchGrain.fine(x / 8, y / 8) * 26
      return edge - (x - LaunchPlace.x + 131 + (y - LaunchPlace.y + 68) * 0.8) - grain
    }
    let planet = Self.planet(stage, intro: intro, face: face, age: age)
    stage.scene.addSublayer(planet)

    let name = stage.film(
      columns: LaunchLetters.Letter.columns, rows: LaunchLetters.Letter.rows, cell: CGSize(width: 4, height: 4),
      at: CGPoint(x: LaunchPlace.x + LaunchLetters.Letter.left, y: LaunchPlace.name), coming,
      key: { Int(min($0, intro) * 60) },
      draw: { time, cells in
        for cell in LaunchLetters.name.flatMap(\.cells) {
          let x = LaunchPlace.x + LaunchLetters.Letter.left + Double(cell.column) * 4
          let old = age(x, LaunchPlace.name + Double(cell.row) * 4, time)
          if old > 0 { cells.set(cell.column, cell.row, old < 44 ? colors.pale : colors.tint) }
        }
      })
    stage.words.addSublayer(name)

    let system = LaunchSystem(stage, in: stage.scene)
    system.light(coming) { time, turn in
      let dot = system.orbit.place(turn).point
      return 0.45 * (age(dot.x, dot.y, time) / 30).unit
    }
    system.go(all) { time in
      let turn = LaunchOrbit.lap(time, from: 0.2)
      let place = system.orbit.place(turn).point
      return age(place.x, place.y, time) > 0 ? turn : nil
    }
    parts = LaunchParts(body: [planet], system: system, light: 0.45) { LaunchOrbit.lap($0, from: 0.2) }
  }

  /// The planet, cell by cell in the light first, then with its shade.
  private static func planet(
    _ stage: LaunchStage, intro: Double, face: Double, age: (Double, Double, Double) -> Double
  ) -> CALayer {
    let isDark = stage.colors.isDark
    let corner = CGPoint(x: LaunchPlace.x - LaunchPlace.planet / 2, y: LaunchPlace.y - LaunchPlace.planet / 2)
    let shown = { (time: Double) in Int(LaunchTurn.face(time, from: face)) }
    let planet = stage.film(
      columns: TurningPlanet.side, rows: TurningPlanet.side, at: corner, .all,
      // Once it stands, only its faces change.
      key: { $0 < intro ? Int($0 * 60) : 1_000 + shown($0) },
      draw: { time, cells in
        for cell in LaunchGlobe.cells(face: shown(time)) {
          let old = age(corner.x + Double(cell.column) * 8, corner.y + Double(cell.row) * 8, time)
          guard old > 0 else { continue }
          let lit = LaunchColor(cell.ground.color)
          let color = old < 16 ? (isDark ? .cloud : LaunchColor(0xFFD9B0)) : old > 84 ? cell.color : lit
          cells.set(cell.column, cell.row, color)
        }
      })
    planet.zPosition = LaunchSystem.Depth.body
    return planet
  }
}

/// How the planet turns: as calmly as while something loads.
enum LaunchTurn {
  static func face(_ seconds: Double, from start: Double = 0) -> Double {
    (start + seconds / 4 * Double(TurningPlanet.faces) + 1e-6).rounded(.down)
  }
}

/// Small stars grow into the planet and the letters.
@MainActor
struct StarsStart {
  let parts: LaunchParts

  init(_ stage: LaunchStage, intro: Double, face: Double) {
    let (all, coming) = (LaunchStage.Stretch.all, LaunchStage.Stretch.intro(intro))
    let wake = { (time: Double) in (time / 0.05).unit }
    /// How many cells the planet is across.
    let side = { (time: Double) in
      max(Int((((time - intro * 0.16) / (intro * 0.7)).soft * 8).snapped(1)) * 2 + 1, 1)
    }
    let shown = { (time: Double) in Int(LaunchTurn.face(time, from: face)) }
    let half = LaunchPlace.planet / 2
    let planet = stage.film(
      columns: TurningPlanet.side, rows: TurningPlanet.side,
      at: CGPoint(x: LaunchPlace.x - half, y: LaunchPlace.y - half), all, key: { side($0) * 1_000 + shown($0) },
      draw: { time, cells in
        let side = side(time)
        let edge = (TurningPlanet.side - side) / 2
        guard side > 1 else { return cells.set(edge, edge, .band) }
        for cell in LaunchGlobe.cells(face: shown(time), side: side) {
          cells.set(edge + cell.column, edge + cell.row, cell.color)
        }
      })
    planet.zPosition = LaunchSystem.Depth.body
    stage.scene.addSublayer(planet)
    stage.fade(planet, coming, wake)

    let system = LaunchSystem(stage, in: stage.scene)
    let spread = { (time: Double) in ((time - intro * 0.5) / (intro * 0.5)).out }
    system.light(coming) { time, _ in 0.45 * spread(time) }
    for (index, dot) in system.dots.enumerated() {
      stage.move(dot, coming) { time in
        let reach = 0.55 + 0.45 * spread(time)
        let opened = LaunchOrbit(width: system.orbit.width * reach, height: system.orbit.height * reach)
        return opened.place(Double(index) / Double(LaunchOrbit.dots)).point
      }
    }
    system.go(all, reach: { 0.55 + 0.45 * spread($0) }, { spread($0) > 0.5 ? LaunchOrbit.lap($0, from: 0.2) : nil })

    Self.addName(to: stage, intro: intro, wake: wake)
    parts = LaunchParts(body: [planet], system: system, light: 0.45) { LaunchOrbit.lap($0, from: 0.2) }
  }

  /// Each letter is a star first, and then a larger one.
  private static func addName(to stage: LaunchStage, intro: Double, wake: (Double) -> Double) {
    for (index, letter) in LaunchLetters.name.enumerated() {
      let place = CGPoint(x: LaunchPlace.x + (letter.middle / 4).snapped(1) * 4, y: LaunchPlace.name + 24)
      let grown = { (time: Double) in (time - intro * (0.34 + 0.055 * Double(index))) / (intro * 0.24) }
      let step = { (time: Double) in
        let grown = grown(time)
        return grown >= 1 ? 3 : grown > 0.5 ? 2 : grown > 0.1 ? 1 : 0
      }
      let steps = [
        stage.dot(8, stage.colors.tint), stage.moon(12), stage.moon(20), stage.shape(letter.rects, stage.colors.tint),
      ]
      for (number, layer) in steps.enumerated() {
        layer.position = number == 3 ? CGPoint(x: LaunchPlace.x, y: LaunchPlace.name) : place
        stage.words.addSublayer(layer)
        stage.play(layer, "opacity", .intro(intro), stepped: true) { time in
          let since = time - intro * 0.035 * Double(index)
          return step(time) == number ? Float((since / 0.05).unit * wake(time)) : 0
        }
      }
    }
  }
}

/// The moon passes before the planet and drops the letters one by one.
@MainActor
struct MoonStart {
  let parts: LaunchParts

  init(_ stage: LaunchStage, intro: Double, face: Double) {
    let (all, coming) = (LaunchStage.Stretch.all, LaunchStage.Stretch.intro(intro))
    let (from, to) = (intro * 0.1, intro * 0.86)
    /// Slower before the planet, and then as fast as it goes on.
    let pass = { (part: Double) in
      let (square, cube) = (part * part, part * part * part)
      return (3 * square - 2 * cube) * 0.5 + (cube - 2 * square + part) * 0.62 + (cube - square) * (to - from) / 3
    }
    let turn = { (time: Double) -> Double in
      let part = (time - from) / (to - from)
      return part < 1 ? pass(part.unit) : (0.5 + ((time - to) / 3 * 32).rounded(.down) / 32).wrapped(1)
    }
    let corner = CGPoint(x: LaunchPlace.x - LaunchPlace.planet / 2, y: LaunchPlace.y - LaunchPlace.planet / 2)
    let shown = { (time: Double) in Int(LaunchTurn.face(time, from: face)) }
    let planet = stage.film(
      columns: TurningPlanet.side, rows: TurningPlanet.side, at: corner, all,
      key: { $0 < intro * 0.32 ? Int($0 * 60) : 1_000 + shown($0) },
      draw: { time, cells in
        let wide = (time / (intro * 0.32)).out * 9.4
        for cell in LaunchGlobe.cells(face: shown(time))
        where hypot(Double(cell.column) - 8, Double(cell.row) - 8) < wide {
          cells.set(cell.column, cell.row, cell.color)
        }
      })
    planet.zPosition = LaunchSystem.Depth.body
    stage.scene.addSublayer(planet)

    let system = LaunchSystem(stage, in: stage.scene)
    system.light(coming) { time, dot in
      let reached = time < from ? -200 : time < to ? system.orbit.place(turn(time)).x : 200
      return system.orbit.place(dot).x <= reached ? 0.45 : 0
    }
    system.go(all) { $0 < from ? nil : turn($0) }

    Self.dropName(on: stage, intro: intro, from: from) { system.orbit.place(pass(($0 - from) / (to - from))) }
    parts = LaunchParts(body: [planet], system: system, light: 0.45, turn: turn)
  }

  /// `moon`: where it is at a moment on its first way over the planet.
  private static func dropName(
    on stage: LaunchStage, intro: Double, from: Double, moon: (Double) -> LaunchOrbit.Place
  ) {
    let (to, fall) = (intro * 0.86, min(intro * 0.3, 0.17))
    for letter in LaunchLetters.name {
      // When the moon is over it.
      var (early, late) = (from, to)
      for _ in 0..<14 {
        let middle = (early + late) / 2
        if moon(middle).x < letter.middle * 0.98 { early = middle } else { late = middle }
      }
      let start = early
      let height = LaunchPlace.y + moon(early).y - 4
      for (color, isFalling) in [(stage.colors.pale, true), (stage.colors.tint, false)] {
        let layer = stage.shape(letter.rects, color)
        stage.words.addSublayer(layer)
        stage.show(layer, .intro(intro)) { $0 >= start && ($0 < start + fall) == isFalling }
        stage.move(layer, .intro(intro), stepped: true) { time in
          let part = ((time - start) / fall).unit
          let hop = time > start + fall && time < start + fall + 0.06 ? 4.0 : 0
          let above = ((LaunchPlace.name - height) * (1 - part * (0.45 + 0.55 * part)) / 4).snapped(1) * 4
          return CGPoint(x: LaunchPlace.x, y: LaunchPlace.name - above - hop)
        }
      }
    }
  }
}
