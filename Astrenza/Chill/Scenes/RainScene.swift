import Foundation

/// A window in the rain. Drops grow on the glass, run down, take others along and leave a wet trail, and the nearest
/// lamp shines in each.
struct RainScene: ChillScene {
  struct Drop {
    var x: Double
    var y: Double
    var radius: Double
    var speed = 0.0
    /// It runs once it is larger than that.
    var goes: Double
    var age = 0
    /// How far it runs until it leaves a small one behind.
    var left = 5.0
  }

  private struct Car {
    var x: Double
    let speed: Double
    let goesAway: Bool
  }

  private let town = RainTown()
  private let room = ChillCells.sheet(RainRoom.draw)
  private let behind = ChillCells()
  private var dice: ChillDice
  private var drops: [Drop] = []
  /// Until which frame a cell of the glass is wet.
  private var wet = [Int](repeating: 0, count: ChillCells.count)
  private var car: Car?
  private var nextCar = 40.0
  private var drawing: Int

  init(_ dice: ChillDice) {
    self.dice = dice
    drawing = Int(self.dice.roll() * Double(FingerDrawing.all.count))
  }

  // MARK: - A frame on

  mutating func step(_ frame: Int, _ surprise: Int?) {
    // Never the same twice running.
    if surprise == 1 { drawing = (drawing + 1 + Int(dice.roll() * 2)) % FingerDrawing.all.count }
    for _ in 0..<2 where drops.count < 78 {
      let (x, y) = (dice.roll(5, 88), pow(dice.roll(), 1.5) * Double(RainTown.low - RainTown.top))
      let size = dice.roll() * dice.roll()
      drops.append(
        Drop(x: x, y: Double(RainTown.top) + y, radius: 0.5 + size * 1.6, goes: dice.roll(1.75, 1)))
    }
    // Those that one leaves behind are among them already.
    var index = 0
    while index < drops.count {
      run(index, frame)
      index += 1
    }
    join()
    drops.removeAll { drop in
      drop.radius == 0 || drop.y >= Double(RainTown.low + 4)
        || (drop.speed == 0 && drop.radius <= 1.2 && Double(drop.age) >= 200 + drop.radius * 200)
    }
    drive(frame)
  }

  private mutating func run(_ index: Int, _ frame: Int) {
    var drop = drops[index]
    defer { drops[index] = drop }
    drop.age += 1
    guard drop.speed > 0 else {
      drop.radius += 0.004
      if drop.radius > drop.goes { drop.speed = 0.2 }
      return
    }
    drop.speed = min(drop.speed + 0.08 * drop.radius, drop.radius * 1.25)
    if dice.roll() < 0.07 { drop.speed *= 0.25 }
    if dice.roll() < 0.25 { drop.x += dice.roll() < 0.5 ? -0.6 : 0.6 }
    let end = drop.y + drop.speed
    let column = ChillCells.cell(min(max(drop.x, 0), Double(ChillCells.columns - 1)))
    for y in stride(from: drop.y, through: end, by: 0.5) {
      let place = ChillCells.index(column, ChillCells.cell(y - 1))
      if wet.indices.contains(place) { wet[place] = frame + 90 }
    }
    drop.y = end
    drop.radius -= 0.009 * drop.speed
    drop.left -= drop.speed
    if drop.left < 0, drops.count < 92 {
      drop.left = dice.roll(5, 12)
      let x = drop.x + dice.roll(-0.5, 1)
      drops.append(Drop(x: x, y: drop.y - drop.radius * 2 - 1, radius: dice.roll(0.5, 0.5), goes: dice.roll(2, 0.8)))
    }
    if drop.radius < 1.3 {
      drop.speed = 0
      drop.goes = dice.roll(1.9, 0.8)
    }
  }

  /// Two that touch become one, and that one runs faster.
  private mutating func join() {
    for first in drops.indices where drops[first].radius > 0 {
      for second in drops.indices where second != first {
        let (large, small) = (drops[first], drops[second])
        guard small.radius > 0, small.radius <= large.radius else { continue }
        let (across, down) = (large.x - small.x, (large.y - small.y) * 0.8)
        let near = (large.radius + small.radius) * 0.8
        guard across * across + down * down < near * near else { continue }
        drops[first].radius = min(cbrt(pow(large.radius, 3) + pow(small.radius, 3)), 3.3)
        drops[second].radius = 0
      }
    }
  }

  private mutating func drive(_ frame: Int) {
    if var car {
      car.x += car.speed
      self.car = car
      if car.x < -30 || car.x > Double(ChillCells.columns + 30) {
        self.car = nil
        nextCar = Double(frame) + dice.roll(70, 170)
      }
    }
    guard car == nil, Double(frame) >= nextCar else { return }
    car =
      dice.roll() < 0.6
      ? Car(x: -20, speed: dice.roll(1.5, 0.7), goesAway: false)
      : Car(x: Double(ChillCells.columns + 20), speed: -1.3 - dice.roll() * 0.6, goesAway: true)
  }

  // MARK: - Drawing

  mutating func draw(on cells: ChillCells, _ frame: Int, _ surprise: Int?) {
    cells.copy(town.picture)
    drawLamps(on: cells, frame)
    let signal = frame % 260 < 120 ? RainInk.teal : frame % 260 < 140 ? RainInk.amber : RainInk.rose
    let shining = drawStreet(on: cells, frame, signal)
    drawRain(on: cells, frame)
    let mist = surprise.map { frame in
      min((Double(frame) / 14).soft, 1 - (Double(frame - 118) / 30).soft)
    }
    let glass = RainGlass(town: town.picture, behind: behind, mist: mist ?? 0, shining: shining)
    if let surprise, let mist, mist > 0 {
      RainGlass.breathe(on: cells, mist, FingerDrawing.all[drawing].cells(at: surprise))
    }
    behind.copy(cells)
    glass.drawTrails(on: cells) { wet[$0] - frame }
    for drop in drops { glass.draw(drop, on: cells) }
    cells.lay(room)
    for (lamp, color) in zip(RainTown.street, shining) {
      drawSill(on: cells, lamp, lamp.ramp == nil ? signal[1] : color)
    }
    drawSteam(on: cells, frame)
  }

  func drawClock(_ time: String, on cells: ChillCells) { RainRoom.drawClock(time, on: cells) }

  private func drawLamps(on cells: ChillCells, _ frame: Int) {
    for lamp in town.lamps {
      let time = frame + lamp.number * 53
      let slot = time / lamp.stays
      let isOn = ChillGrain.hash(slot, lamp.number, 11) > 0.25
      let wasOn = ChillGrain.hash(slot - 1, lamp.number, 11) > 0.25
      let changes = time % lamp.stays < 3
      guard isOn || (wasOn && changes) else { continue }
      cells.shine(lamp.x, lamp.y, lamp.radius, lamp.ramp, isOn && !changes ? lamp.light : 0)
    }
  }

  /// The large lights, what lies of them on the street, and a car. Returns the colour each of them has now.
  private func drawStreet(on cells: ChillCells, _ frame: Int, _ signal: [UInt8]) -> [UInt8] {
    let shining = RainTown.street.map { lamp in
      let ramp = lamp.ramp ?? signal
      let flickers = lamp.ramp != nil && ChillGrain.hash(frame >> 1, ChillCells.cell(lamp.x)) > 0.985 ? 1 : 0
      cells.lie(lamp.x, lamp.radius, ramp, lamp.light + 1 - flickers, frame)
      cells.shine(lamp.x, lamp.y, lamp.radius, ramp, lamp.light - flickers)
      return ramp[lamp.light + 1]
    }
    if let car {
      let (ramp, light) = car.goesAway ? (RainInk.rose, 2) : (RainInk.amber, 3)
      for side in [-7.0, 7] {
        cells.lie(car.x + side, 4.4, ramp, light, frame)
        cells.shine(car.x + side, Double(RainTown.road + 1), car.goesAway ? 3.4 : 4.6, ramp, light)
      }
    }
    return shining
  }

  /// Out there it rains too.
  private func drawRain(on cells: ChillCells, _ frame: Int) {
    for number in 0..<22 {
      let way = Double(frame) * (9 + ChillGrain.hash(number, 1) * 5) + ChillGrain.hash(number, 2) * 400
      let y = way.wrapped(230) - 20
      let x = (ChillGrain.hash(number, 3, Int(way / 230)) * 120 - y * 0.12).wrapped(104)
      for step in 0..<8 {
        let place = (x: x - Double(step) * 0.14, y: y + Double(step))
        let color = cells.see(place.x, place.y)
        if color < 4 { cells.put(place.x, place.y, RainInk.light(color)) }
      }
    }
  }

  private func drawSill(on cells: ChillCells, _ lamp: RainTown.StreetLamp, _ color: UInt8) {
    let half = lamp.radius * 0.6
    for x in ChillCells.cell(lamp.x - half)..<Int(ceil(lamp.x + half)) where cells.see(x, RainTown.low) == 4 {
      cells.set(x, RainTown.low, color)
    }
  }

  private func drawSteam(on cells: ChillCells, _ frame: Int) {
    let time = Double(frame)
    for step in 0..<19 {
      let high = Double(step)
      let sway = sin(high * 0.42 - time * 0.16) * (1 + high * 0.13) + sin(time * 0.05) * 1.5
      let (x, y) = (Double(RainRoom.cupX + 7) + sway, Double(RainRoom.cupY - step))
      if high < 16 - (time * 0.5 + high).wrapped(3), ChillGrain.field(high * 0.3, time * 0.13, 9) > 0.28 {
        cells.put(x, y, RainInk.light(RainInk.light(cells.see(x, y))))
      }
      if step > 3, step < 13 { cells.put(x + 1, y, RainInk.light(cells.see(x + 1, y))) }
    }
  }
}
