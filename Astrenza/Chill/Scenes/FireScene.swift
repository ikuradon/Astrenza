import Foundation

/// A fireplace, and a cat that sleeps before it. The light of the room comes from the two halves of the fire.
struct FireScene: ChillScene {
  private struct Ember {
    var x = 0.0
    var y = 0.0
    var drift = 0.0
    var speed = 0.0
    var age = 0.0
    var life = 0.0
    /// For how many frames it is not there.
    var waits: Double
  }

  private let room = FireRoom()
  private let shelf = ChillCells.sheet(FireThings.drawShelf)

  private var dice: ChillDice
  private var embers: [Ember] = []

  init(_ dice: ChillDice) {
    self.dice = dice
    for _ in 0..<16 { embers.append(Ember(waits: self.dice.roll() * 40)) }
  }

  mutating func step(_ frame: Int, _ surprise: Int?) {
    for index in embers.indices {
      var ember = embers[index]
      if ember.waits > 0 {
        ember.waits -= 1
        if ember.waits <= 0 {
          ember.x = dice.roll(30, 38)
          ember.y = 134 - dice.roll() * 14
          (ember.drift, ember.speed) = (0, dice.roll(0.9, 1.5))
          (ember.age, ember.life) = (0, dice.roll(22, 34))
        }
      } else {
        ember.drift = (ember.drift + (dice.roll() - 0.5) * 0.5) * 0.85
        ember.x += ember.drift
        ember.y -= ember.speed
        ember.age += 1
        if ember.age > ember.life || !FireRoom.isInside(ChillCells.cell(ember.x), ChillCells.cell(ember.y)) {
          ember.waits = dice.roll(4, 50)
        }
      }
      embers[index] = ember
    }
  }

  mutating func draw(on cells: ChillCells, _ frame: Int, _ surprise: Int?) {
    let time = Double(frame)
    func half(_ fast: Double, _ slow: Double) -> Double { 0.64 + 0.42 * fast + 0.3 * (slow - 0.5) }
    let left = half(ChillGrain.noise(time * 0.27, 1), ChillGrain.noise(time * 0.1, 2))
    let right = half(ChillGrain.noise(time * 0.24 + 50, 3), ChillGrain.noise(time * 0.09, 4))
    room.draw(on: cells, left, right)
    cells.lay(shelf)
    FireThings.drawGlobe(on: cells, frame)
    FireThings.drawCandle(on: cells, frame)
    drawCoals(on: cells, time)
    Log(from: (33, 139), to: (70, 133), radius: 4, number: 1).draw(on: cells, time)
    Log(from: (30, 133), to: (64, 140), radius: 4, number: 2).draw(on: cells, time)
    drawFlames(on: cells, time)
    Log(from: (26, 140), to: (74, 142), radius: 3.4, number: 3).draw(on: cells, time)
    for x in [28, 49, 69] {
      cells.rect(x, 142, 2, 5, 0)
      cells.rect(x - 1, 146, 4, 1, 1)
    }
    for ember in embers where ember.waits <= 0 && ember.y > 0 {
      let color: UInt8 = ember.age < ember.life * 0.4 ? 11 : ember.age < ember.life * 0.75 ? 9 : 8
      cells.put(ember.x, ember.y, color)
    }
    var cat = FireCat(frame: frame, light: (left + right) / 2 - 0.35)
    if let surprise {
      Marshmallow(frame: surprise).draw(on: cells)
      cat.look(surprise)
    }
    cat.draw(on: cells)
    FireThings.drawMug(on: cells, frame)
  }

  func drawClock(_ time: String, on cells: ChillCells) {
    ChillDigits.draw(time, on: cells, middle: 49, top: 21, 7, under: 1)
  }

  // MARK: - The fire

  private func drawCoals(on cells: ChillCells, _ time: Double) {
    for x in 25..<74 {
      let top = 144 - 4 * sqrt(max(1 - pow(Double(x - FireRoom.middle) / 25, 2), 0))
      for y in 140..<FireRoom.floor where Double(y) >= top {
        let glow = ChillGrain.noise(time * 0.1 + ChillGrain.hash(x >> 1, y >> 1) * 9, x) * 0.45
        let heat = ChillGrain.field(Double(x) * 0.4, Double(y) * 0.6, 3) * 0.7 + glow
        cells.set(x, y, heat > 0.82 ? 11 : heat > 0.66 ? 10 : heat > 0.5 ? 9 : heat > 0.36 ? 8 : 3)
      }
    }
  }

  /// Tongues, each of its own height, that stay under the arch.
  private func drawFlames(on cells: ChillCells, _ time: Double) {
    let sway = (ChillGrain.noise(time * 0.08, 6) - 0.5) * 10
    let tall = 31 + 11 * ChillGrain.noise(time * 0.16, 9)
    for y in FireRoom.top..<143 {
      let (down, high) = (Double(y), Double(143 - y) / tall)
      for x in FireRoom.left..<FireRoom.right where FireRoom.isInside(x, y) {
        let blown = (ChillGrain.field(Double(x) * 0.06, down * 0.09 + time * 0.34, 5) - 0.5) * 13 * high
        let across = (Double(x - FireRoom.middle) - sway * high * high - blown) / 27
        let wide = 1 - across * across
        guard wide > 0 else { continue }
        let lick =
          ChillGrain.field(across * 4.2 + 30, down * 0.085 + time * 0.42, 1) * 0.62
          + ChillGrain.field(across * 9 + 7, down * 0.17 + time * 0.74, 2) * 0.38
        let tongue = 0.55 + 0.45 * ChillGrain.noise(across * 2.6 + time * 0.05, 11)
        let heat = pow(wide, 0.6) * (0.55 + 0.75 * lick) * tongue * 1.55
        let loss = high * (0.78 + 0.35 * (1 - wide)) + (lick < 0.34 ? 0.16 : 0) + max(100 - down, 0) * 0.055
        let burns = heat - loss
        guard burns > 0.06 else { continue }
        cells.set(x, y, burns > 0.78 ? 12 : burns > 0.56 ? 11 : burns > 0.35 ? 10 : burns > 0.19 ? 9 : 8)
      }
    }
  }

  /// A round piece of wood, glowing where it burns.
  private struct Log {
    let from: (x: Double, y: Double)
    let to: (x: Double, y: Double)
    let radius: Double
    let number: Int

    func draw(on cells: ChillCells, _ time: Double) {
      let long = hypot(to.x - from.x, to.y - from.y)
      for along in stride(from: 0, through: long, by: 0.5) {
        let (x, y) = ((along / long).mix(from.x, to.x), (along / long).mix(from.y, to.y))
        let warmth = sin(time * 0.09 + along * 0.15 + Double(number)) * 0.12
        for down in stride(from: -radius, through: radius, by: 1) {
          let glow = ChillGrain.field(along * 0.22 + Double(number * 9), down * 0.5, 6) + warmth
          cells.put(x, y + down, color(glow, down))
        }
      }
      cells.oval(from.x, from.y, radius * 0.7, radius) { $0.out > 0.6 ? 4 : $0.out > 0.2 ? 6 : 5 }
    }

    private func color(_ glow: Double, _ down: Double) -> UInt8 {
      if down > radius * 0.3 { return glow > 0.72 ? 10 : glow > 0.55 ? 9 : 8 }
      if down < -radius * 0.5 { return glow > 0.62 ? 5 : 3 }
      return glow > 0.74 ? 8 : 2
    }
  }
}

/// The surprise of the fireplace: somebody toasts a marshmallow, white at first, then brown from the side of the fire.
struct Marshmallow {
  let frame: Int

  func draw(on cells: ChillCells) {
    let time = Double(frame)
    let comes = (time / 16).soft * (1 - ((time - 106) / 14).soft)
    Self.draw(
      on: cells, ChillCells.cell(comes.mix(118, 65)), ChillCells.cell(103 + sin(time * 0.3) * 0.8),
      done: time.part(24, 84))
  }

  /// `done`: 0 to 1.
  static func draw(on cells: ChillCells, _ x: Int, _ y: Int, done: Double) {
    for step in 0..<60 {
      let (along, down) = (Double(x + 9 + step), Double(y + 5) + Double(step) * 0.62)
      cells.put(along, down, 6)
      cells.put(along, down + 1, 3)
    }
    for row in -1..<13 {
      for column in -1..<12 {
        let (isSide, isEnd) = (column < 0 || column > 10, row < 0 || row > 11)
        if isSide || isEnd {
          // Its dark edge, round at the corners.
          let isRound = isSide ? row > 0 && row < 11 : column > 0 && column < 10
          if isSide != isEnd, isRound { cells.set(x + column, y + row, 1) }
        } else if min(column, 10 - column) + min(row, 11 - row) >= 1 {
          cells.set(x + column, y + row, color(column, row, done))
        }
      }
    }
  }

  private static func color(_ column: Int, _ row: Int, _ done: Double) -> UInt8 {
    let grain = (ChillGrain.field(Double(column) * 0.4, Double(row) * 0.4, 3) - 0.5) * 0.5
    let heat = done * 1.36 - Double(column) / 11 * 0.5 - Double(11 - row) / 12 * 0.75 + grain
    if heat > 1 { return 5 }
    if heat > 0.72 { return 6 }
    if heat > 0.48 { return 7 }
    return heat > 0.3 || row > 9 || column > 9 ? 15 : 12
  }
}
