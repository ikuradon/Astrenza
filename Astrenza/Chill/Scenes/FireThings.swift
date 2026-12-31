import Foundation

/// What stands on the shelf over the fire, and the cocoa before it.
enum FireThings {
  /// Books and a candle; the planet turns, and the flame burns.
  static func drawShelf(on cells: ChillCells) {
    let shelf = FireRoom.shelf
    func book(_ x: Int, _ width: Int, _ height: Int, _ color: UInt8, _ dark: UInt8) {
      cells.rect(x, shelf - height, width, height, color)
      cells.rect(x + width - 1, shelf - height, 1, height, dark)
      cells.rect(x, shelf - height + 2, width, 1, dark)
      cells.rect(x, shelf - 4, width, 1, dark)
    }
    book(8, 4, 15, 5, 3)
    book(12, 3, 13, 14, 13)
    book(15, 5, 16, 4, 2)
    book(20, 3, 12, 6, 4)
    // One leans on the others.
    for step in 0..<13 {
      let lean = Double(step) * 0.33
      for (x, color) in [(24.0, 13), (25, 14), (26, 13)] as [(Double, UInt8)] {
        cells.put(x + lean, Double(shelf - step), color)
      }
    }
    cells.rect(80, shelf - 1, 9, 1, 6)
    cells.rect(81, shelf - 2, 7, 1, 7)
    cells.rect(82, shelf - 11, 5, 9, 15)
    cells.rect(86, shelf - 11, 1, 9, 6)
    cells.rect(83, shelf - 12, 3, 1, 15)
    cells.set(84, shelf - 13, 2)
    cells.set(82, shelf - 10, 12)
    cells.set(82, shelf - 9, 12)
    cells.rect(85, shelf - 10, 1, 4, 11)
  }

  /// A small planet on a stand.
  static func drawGlobe(on cells: ChillCells, _ frame: Int) {
    let (x, y, radius) = (50, FireRoom.shelf - 13, 7.6)
    cells.rect(x - 4, FireRoom.shelf - 1, 9, 1, 4)
    cells.rect(x - 2, FireRoom.shelf - 3, 5, 2, 3)
    cells.set(x, FireRoom.shelf - 4, 5)
    cells.set(x, FireRoom.shelf - 5, 5)
    let turn = Double(frame / 12) * 0.22
    cells.oval(Double(x), Double(y), radius, radius) { spot in
      let edge = sqrt(max(1 - spot.down * spot.down, 0.01))
      let angle = asin(min(max(spot.across / edge, -1), 1)) / .pi
      let ground = ChillGrain.clouds(
        angle * 5 + 40 + spot.across * 0.6 + turn, spot.down * 2.6 + spot.across * 1.1 + 9, 4)
      let isDark = spot.across * 0.7 + spot.down * 0.7 > 0.42
      let kind = ground < 0.4 ? 0 : ground < 0.56 ? 1 : 2
      return (isDark ? [8, 5, 6] : [9, 7, 15])[kind]
    }
    for step in stride(from: 0, to: 40, by: 2) {
      let angle = Double(step) / 40 * 2 * .pi
      let (across, down) = (cos(angle) * 13, sin(angle) * 3.4)
      if sin(angle) < 0, abs(across) < radius { continue }
      cells.put(Double(x) + across * 0.96 + down * 0.28, Double(y) + down * 0.96 - across * 0.28, 11)
    }
  }

  static func drawCandle(on cells: ChillCells, _ frame: Int) {
    let (time, x, y) = (Double(frame), 84, FireRoom.shelf - 13)
    let sway = ChillCells.cell(sin(time * 0.7) * 0.6 + (ChillGrain.noise(time * 0.3, 8) - 0.5) * 1.6)
    cells.set(x, y, 9)
    cells.rect(x - 1, y - 3, 3, 3, 10)
    cells.set(x, y - 1, 12)
    cells.set(x, y - 2, 11)
    cells.set(x + (sway > 0 ? 1 : 0), y - 4, 10)
    if frame % 5 < 3 { cells.set(x + sway, y - 5, 9) }
  }

  static func drawMug(on cells: ChillCells, _ frame: Int) {
    let (time, x, y) = (Double(frame), 74, 169)
    cells.oval(Double(x + 6), Double(y + 13), 9, 2.4, 2)
    cells.rect(x, y + 2, 11, 11, 14)
    cells.rect(x + 1, y + 13, 9, 1, 13)
    cells.rect(x, y + 1, 11, 1, 7)
    cells.rect(x + 1, y + 2, 9, 1, 4)
    cells.rect(x, y + 2, 1, 10, 7)
    cells.rect(x + 8, y + 3, 3, 10, 13)
    cells.rect(x + 11, y + 4, 3, 1, 14)
    cells.rect(x + 13, y + 5, 1, 4, 13)
    cells.rect(x + 11, y + 9, 2, 1, 13)
    cells.rect(x + 1, y + 6, 7, 2, 15)
    for step in 0..<13 {
      let high = Double(step)
      let sway = sin(high * 0.5 - time * 0.17) * (1 + high * 0.12)
      guard ChillGrain.field(high * 0.3, time * 0.14, 9) > 0.36 else { continue }
      let color = cells.see(Double(x + 5) + sway, Double(y - step))
      if color < 6 { cells.put(Double(x + 5) + sway, Double(y - step), color + 1) }
    }
  }
}

/// The cat lies curled, its head to the left on its paws. Drawn from rounds, so that it can breathe.
struct FireCat {
  private static let dark: UInt8 = 13
  private static let middle: UInt8 = 14
  private static let pale: UInt8 = 15
  private static let ear = ChillSprite("..h...", ".hmh..", ".hmmh.", "hmiimh", "hmiimm", "hmiimm", "mmmmmm")
  /// The middle of its body.
  private static let x = 34
  private static let y = 171

  private let frame: Int
  /// Of the fire, on its back.
  private let light: Double
  /// How far its eyes are open: 0 to 1.
  private var eyes = 0.0
  private var twitches: Bool

  init(frame: Int, light: Double) {
    (self.frame, self.light) = (frame, light)
    twitches = frame % 137 < 3 || frame % 137 == 6
  }

  /// It opens an eye for the marshmallow, and then the other.
  mutating func look(_ surprise: Int) {
    let time = Double(surprise)
    let open = time.part(30, 32) * (1 - time.part(112, 114))
    eyes = surprise % 40 == 20 ? 0 : open * (surprise > 56 ? 1 : 0.8)
    if surprise > 26, surprise < 32 { twitches = true }
  }

  func draw(on cells: ChillCells) {
    let breath = sin(Double(frame) * 0.16) > 0.1 ? 1.0 : 0
    // Its shadow falls towards us.
    cells.oval(Double(Self.x + 2), Double(Self.y + 11), 25, 4) { spot in
      spot.out < 0.8 || !(spot.x + spot.y).isMultiple(of: 2) ? 2 : nil
    }
    drawBack(on: cells, breath)
    cells.oval(Double(Self.x + 14), Double(Self.y + 4), 9, 6.5) { spot in
      spot.out > 0.8 && (spot.down < 0.1 || spot.across < -0.3) ? Self.dark : Self.middle
    }
    drawTail(on: cells)
    drawHead(on: cells)
  }

  private func drawBack(on cells: ChillCells, _ breath: Double) {
    let top = Double(Self.y - 1) - breath + (breath > 0 ? 0.5 : 0)
    cells.oval(Double(Self.x + 3), top, 20, 10.5 + breath * 0.5) { spot in
      if spot.down < 0, spot.out > 0.8, spot.across > -0.75, spot.across < 0.92 {
        return light > 0.52 + spot.dither * 0.25 ? 7 : 6
      }
      if spot.down < -0.05, spot.down > -0.95 {
        let bow = ChillCells.cell(spot.down * spot.down * 7)
        let stripe = (spot.x + bow - Self.x + 70) % 7
        if stripe < 2, spot.down < -0.12 - (stripe > 0 ? 0.1 : 0) { return Self.dark }
      }
      return spot.out > 0.9 && spot.down > 0.2 ? Self.dark : Self.middle
    }
  }

  /// About the body, its tip before the paws.
  private func drawTail(on cells: ChillCells) {
    for step in 0...83 {
      let part = Double(step) * 0.012
      let angle = part.mix(-0.25, 2.5)
      let (x, y) = (Double(Self.x + 3) + cos(angle) * 21.5, Double(Self.y + 1) + sin(angle) * 9.8)
      let (width, isTip) = (part.mix(2.3, 1.7), part > 0.86)
      let color = isTip ? Self.pale : Int(part * 15).isMultiple(of: 3) ? Self.dark : Self.middle
      let lift = isTip && frame % 90 < 5 ? 1.0 : 0
      for across in -2...2 {
        for down in -2...2 where Double(across * across + down * down) < width * width {
          cells.put(x + Double(across), y + Double(down) - lift, color)
        }
      }
    }
  }

  private func drawHead(on cells: ChillCells) {
    let (x, y) = (Self.x - 13, Self.y + 2)
    let rim: UInt8 = light > 0.4 ? 7 : 6
    let flick = twitches ? 1 : 0
    let colors: [Character: UInt8] = ["h": rim, "m": Self.middle, "i": 4, "d": Self.dark]
    cells.draw(Self.ear, x - 9, y - 10, colors)
    cells.draw(Self.ear, x + 4 + flick, y - 10 + flick, colors, isFlipped: true)
    cells.oval(Double(x), Double(y), 9, 6.6) { spot in
      if spot.down < -0.8 { return rim }
      let isShaded = spot.out > 0.84 && spot.across > 0.3 && spot.down > -0.7
      if isShaded || (spot.out > 0.93 && spot.down > 0.1) { return Self.dark }
      if spot.down > 0.2, abs(spot.across) < 0.55 - (spot.down - 0.2) * 0.3 { return Self.pale }
      return spot.down < -0.3 && [0, 2].contains(abs(spot.x - x)) ? Self.dark : Self.middle
    }
    drawEye(on: cells, Double(x) - 4.5, y, isOpen: eyes > 0.5)
    drawEye(on: cells, Double(x) + 4.5, y, isOpen: eyes > 0.9)
    cells.rect(x - 1, y + 2, 2, 1, 5)
    cells.set(x, y + 3, 3)
    // The paws under it.
    cells.oval(Double(x + 1), Double(y + 7), 6, 2) { $0.down > 0.5 ? Self.dark : Self.pale }
    cells.rect(x + 1, y + 7, 1, 2, Self.dark)
  }

  private func drawEye(on cells: ChillCells, _ x: Double, _ y: Int, isOpen: Bool) {
    guard isOpen else {
      for (across, down) in [(-1.4, 0.0), (-0.4, 1), (0.6, 1), (1.6, 0)] { cells.put(x + across, Double(y) + down, 0) }
      return
    }
    cells.rect(ChillCells.cell(x - 1), y - 1, 3, 2, 11)
    cells.rect(ChillCells.cell(x), y - 1, 1, 2, 0)
  }
}
