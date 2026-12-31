import Foundation

/// The far side of the moon: somebody sits there and looks at the app's planet as it rises. Shooting stars fall, and
/// the planet's own small moon goes round it.
struct MoonScene: ChillScene {
  private struct Star {
    let x: Int
    let y: Int
    let light: Double
    let number: Int
  }

  private struct FallingStar {
    let x: Double
    let y: Double
    let across: Double
    let down: Double
    let life: Double
    var age = 0.0
  }

  private let back = ChillCells.sheet(Self.drawSky)
  private let ground = ChillCells.sheet(MoonGround.draw)
  private let edges = (0..<ChillCells.columns).map { MoonGround.edge(Double($0)) }
  private let stars: [Star]
  private var dice: ChillDice
  private var falling: FallingStar?
  private var nextFall = 25.0

  init(_ dice: ChillDice) {
    self.dice = dice
    stars = (0..<150).compactMap { number in
      let (x, y) = (Int(ChillGrain.hash(number, 1) * 98), Int(ChillGrain.hash(number, 2) * 150))
      let light = ChillGrain.hash(number, 3)
      // Few where the time may stand.
      let isBehindTheClock = y > 17 && y < 37 && x > 26 && x < 72 && light < 0.97
      return isBehindTheClock ? nil : Star(x: x, y: y, light: light, number: number)
    }
  }

  mutating func step(_ frame: Int, _ surprise: Int?) {
    if var star = falling {
      star.age += 1
      falling = star
      if star.age > star.life {
        falling = nil
        nextFall = Double(frame) + dice.roll(45, 110)
      }
    }
    guard falling == nil, Double(frame) >= nextFall else { return }
    let side = dice.roll() < 0.5 ? -1.0 : 1
    let (x, y) = (dice.roll(side > 0 ? 0 : 48, 50), dice.roll(6, 58))
    let (across, down) = (side * dice.roll(3.4, 2), dice.roll(1.3, 1.5))
    falling = FallingStar(x: x, y: y, across: across, down: down, life: dice.roll(9, 7))
  }

  mutating func draw(on cells: ChillCells, _ frame: Int, _ surprise: Int?) {
    let time = Double(frame)
    cells.copy(back)
    drawStars(on: cells, time)
    // It rises and sets in seven minutes, and is wholly under the edge when the next one begins.
    let day = ((time + 500) / 4200).wrapped(1)
    let planet = MoonPlanet(
      x: 55 + (day - 0.24) * 18, y: 178 - 96 * pow(max(sin(.pi * day), 0), 0.8), turn: time * 0.055,
      moon: time * 0.0045 + 0.1)
    planet.draw(on: cells)
    cells.lay(ground)
    drawLight(of: planet, on: cells)
    MoonPeople.drawSitting(on: cells, looksUp: frame % 170 > 150)
    if let surprise { MoonPeople.drawRabbit(on: cells, surprise) }
  }

  func drawClock(_ time: String, on cells: ChillCells) { ChillDigits.draw(time, on: cells, middle: 49, top: 22, 7) }

  /// The Milky Way.
  private static func drawSky(on cells: ChillCells) {
    for y in 0..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        let (across, down) = (Double(x), Double(y))
        let bend = (ChillGrain.field(across * 0.06, down * 0.06, 5) - 0.5) * 26
        let far = abs((across - 20) * 0.5 + (down - 88) * 0.62 - 8 + bend) / 26
        let light = max(1 - far, 0) * (0.35 + ChillGrain.clouds(across * 0.09, down * 0.09, 6) * 0.95)
        let dither = ChillGrain.dither(x, y)
        cells.set(x, y, light > 0.66 + dither * 0.06 ? 2 : light > 0.36 + dither * 0.08 ? 1 : 0)
      }
    }
  }

  private func drawStars(on cells: ChillCells, _ time: Double) {
    for star in stars {
      let light = ChillGrain.noise(time * 0.07 + Double(star.number) * 7.7, star.number)
      let color: UInt8 =
        if star.light > 0.9 {
          light > 0.3 ? 8 : 6
        } else if star.light > 0.6 {
          light > 0.45 ? 6 : 5
        } else {
          light > 0.5 ? 5 : 4
        }
      cells.set(star.x, star.y, color)
      guard star.light > 0.955 else { continue }
      for (across, down) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
        cells.set(star.x + across, star.y + down, light > 0.55 ? 5 : 3)
      }
    }
    guard let star = falling else { return }
    let speed = hypot(star.across, star.down)
    let fades = star.age > star.life - 4 ? (star.life - star.age) / 4 : 1
    for step in stride(from: 0, to: min(star.age * speed, 22) * fades, by: 1) {
      let (x, y) = (star.x + star.across * star.age, star.y + star.down * star.age)
      let color: UInt8 = step < 2 ? 8 : step < 6 ? 7 : step < 12 ? 6 : 4
      cells.put(x - star.across / speed * step, y - star.down / speed * step, color)
    }
  }

  /// The planet shines on the ground before it, the more of it is up the wider.
  private func drawLight(of planet: MoonPlanet, on cells: ChillCells) {
    let shines = ((178 - planet.y) / 30).unit
    for x in 0..<ChillCells.columns {
      let near = shines - abs(Double(x) - planet.x) / 44
      guard near > 0 else { continue }
      let edge = edges[x]
      for y in stride(from: ChillCells.cell(edge), to: Int(ceil(edge + 13)), by: 1) {
        let color = cells.see(x, y)
        guard color > 3, color < 8 else { continue }
        let down = (Double(y) - edge) / 13
        guard ChillGrain.dither(x, y) + 0.5 < near * (1 - down) * 1.25 else { continue }
        cells.set(x, y, Double(y) < edge + 1 ? 11 : color > 4 ? 14 : 12)
      }
    }
  }
}

/// The app's planet over the moon's edge: its rows with ragged edges, so that it bears being large.
struct MoonPlanet {
  let x: Double
  let y: Double
  let turn: Double
  /// How far round its moon is.
  let moon: Double

  private static let radius = 29.0
  private static let rows = [
    "bbbbb", "bbbbbbsss", "bbbbsssssss", "bbbsscccssbbb", "bsssccccsbbbbbs", "ssssccbbbbbssss", "sscccbbbbbsscccss",
    "ssbbbbbsssccccsss", "bbbbbssssssssssss", "bbsssssssssssssbb", "ssssssssssssssbcc", "sssssssssssbccb",
    "sssssssssbcbbbb", "sssssbccbsbbb", "ssccbssbbbb", "cssbbbbbb", "bbbbb",
  ].map(Array.init)

  func draw(on cells: ChillCells) {
    let dots = (0..<56).map { way(Double($0) / 56) }
    let small = way(moon)
    for dot in dots where dot.isBehind && dot.y < 155 { cells.put(dot.x, dot.y, 15) }
    if small.isBehind { drawMoon(small, on: cells) }
    drawBall(on: cells)
    for dot in dots where !dot.isBehind { cells.put(dot.x, dot.y, 15) }
    if !small.isBehind { drawMoon(small, on: cells) }
  }

  private struct Place {
    let x: Double
    let y: Double
    let isBehind: Bool
  }

  private func way(_ part: Double) -> Place {
    let angle = Double.pi - part * 2 * .pi
    let (across, down, tilt) = (46 * cos(angle), 11.4 * sin(angle), -16 * Double.pi / 180)
    return Place(
      x: x + across * cos(tilt) - down * sin(tilt), y: y + across * sin(tilt) + down * cos(tilt),
      isBehind: sin(angle) < 0)
  }

  private func drawMoon(_ place: Place, on cells: ChillCells) {
    let (left, top) = (ChillCells.cell(place.x), ChillCells.cell(place.y))
    cells.rect(left - 2, top - 1, 5, 3, 15)
    cells.rect(left - 1, top - 2, 3, 5, 15)
    cells.put(place.x - 1, place.y - 1, 7)
    cells.put(place.x, place.y - 1, 7)
  }

  private func drawBall(on cells: ChillCells) {
    cells.oval(x, y, Self.radius, Self.radius) { spot in
      guard spot.y <= 160 else { return nil }
      let (across, down) = (Double(spot.x), Double(spot.y))
      // Never nothing: at its very top it has no width.
      let half = max(sqrt(max(1 - spot.down * spot.down, 0)), 0.001)
      let ragged = (ChillGrain.field(across * 0.23 - turn * 0.8, down * 0.3, 4) - 0.5) * 1.1
      let row = Self.rows[min(max(Int(floor((spot.down + 1) * 8.5 + ragged)), 0), 16)]
      let rough = (ChillGrain.field(down * 0.28, across * 0.2 + 9, 5) - 0.5) * 1.3
      let place = ((spot.across / half + 1) * 8.5 - turn + rough).wrapped(34)
      // Its other side is this one, seen from behind.
      let near = place < 17 ? place : max(33.999 - place, 0)
      let ground = row[min(Int(near / 17 * Double(row.count)), row.count - 1)]
      let isDark = pow(spot.across + 0.3, 2) + pow(spot.down + 0.34, 2) > 1.06
      switch ground {
      case "b": return isDark ? 12 : 9
      case "s": return isDark ? 13 : 10
      default: return isDark ? 14 : 11
      }
    }
  }
}
