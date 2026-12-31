import Foundation

/// What stands before the rainy window, in the light of a lamp in the room.
enum RainRoom {
  static let cupX = 75
  static let cupY = 159

  static func draw(on cells: ChillCells) {
    let (top, low) = (RainTown.top, RainTown.low)
    let (wide, high) = (ChillCells.columns, ChillCells.rows)
    // The blind, rolled up.
    cells.rect(0, 0, wide, top - 1, 1)
    for y in stride(from: 2, to: top - 3, by: 4) {
      cells.rect(0, y, wide, 1, 2)
      cells.rect(0, y + 2, wide, 1, 0)
    }
    cells.rect(0, top - 4, wide, 3, 2)
    cells.rect(0, top - 4, wide, 1, 3)
    cells.rect(0, top - 1, wide, 1, 0)
    cells.rect(86, top, 1, 15, 3)
    cells.oval(86, Double(top + 17), 1.2, 2.2, 5)
    // The frame.
    cells.rect(0, top, 4, low - top, 1)
    cells.rect(3, top, 1, low - top, 3)
    cells.rect(wide - 4, top, 4, low - top, 0)
    cells.rect(wide - 4, top, 1, low - top, 2)
    // The sill.
    cells.rect(0, low, wide, 3, 1)
    cells.rect(0, low, wide, 1, 4)
    cells.rect(0, low + 3, wide, 13, 2)
    cells.rect(0, low + 3, wide, 1, 3)
    for x in 0..<wide {
      if ChillGrain.field(Double(x) * 0.11, 4, 6) > 0.55 { cells.set(x, low + 7, 1) }
      if ChillGrain.field(Double(x) * 0.09, 9, 6) > 0.5 { cells.set(x, low + 12, 1) }
    }
    cells.rect(0, low + 16, wide, 3, 3)
    cells.rect(0, low + 16, wide, 1, 4)
    cells.rect(0, low + 19, wide, 2, 0)
    cells.rect(0, low + 21, wide, high, 1)
    for x in stride(from: 6, to: wide, by: 14) {
      cells.rect(x, low + 21, 1, high, 0)
      cells.rect(x + 1, low + 23, 1, high, 2)
    }
    drawCup(on: cells)
    drawPlant(on: cells)
  }

  /// It says the time beside the cup.
  static func drawClock(_ time: String, on cells: ChillCells) {
    cells.rect(33, 160, 34, 17, 0)
    cells.rect(29, 159, 44, 18, 0)
    cells.rect(29, 159, 44, 1, 4)
    cells.rect(29, 160, 1, 17, 3)
    cells.rect(72, 160, 1, 17, 2)
    cells.rect(32, 177, 5, 1, 1)
    cells.rect(65, 177, 5, 1, 1)
    ChillDigits.draw(time, on: cells, middle: 51, top: 163, 11)
  }

  private static let cup = ChillSprite(
    "...aaaaaaaa.......",
    ".aaddddddddaa.....",
    "adccccccccccda....",
    "aadccccccccdab....",
    "abaaddddddaabc....",
    "abbbaaaaaabbbbbb..",
    "abbbbbbbbbbbccbbb.",
    "abbbbbbbbbbbcc..bb",
    "abbbbbbbbbbbcc...b",
    "abbbbbbbbbbbcc...b",
    "abbbbbbbbbbbcc...b",
    "abbbbbbbbbbbcc..cc",
    "abbbbbbbbbbbccccc.",
    "abbbbbbbbbbbcccc..",
    "abbbbbbbbbbbcc....",
    "abbbbbbbbbbbcc....",
    ".bbbbbbbbbbcc.....",
    "..dcccccccdd......")
  /// The planet on it.
  private static let sign = ChillSprite(
    "...###...", "..#####.#", "..#####.#", "..####.##", "#.##..##.", "#...###..", ".#####...", "...###...")

  private static func drawCup(on cells: ChillCells) {
    cells.draw(cup, cupX - 1, cupY + 1, ["a": 11, "b": 10, "c": 9, "d": 8])
    cells.rect(cupX, cupY + 19, 14, 1, 1)
    cells.draw(sign, cupX + 1, cupY + 8, ["#": 15])
  }

  private struct Leaf {
    let bend: Double
    let height: Double
    let width: Double
    let edge: UInt8

    init(_ bend: Double, _ height: Double, _ width: Double, _ edge: UInt8) {
      (self.bend, self.height, self.width, self.edge) = (bend, height, width, edge)
    }
  }

  private static let leaves = [
    Leaf(-11, 15, 1.6, 4), Leaf(11, 13, 1.6, 4), Leaf(5, 27, 2, 5), Leaf(-7, 23, 2, 6), Leaf(8, 19, 2, 6),
    Leaf(-1, 32, 2.3, 6),
  ]

  private static func drawPlant(on cells: ChillCells) {
    cells.rect(7, 166, 17, 3, 9)
    cells.rect(7, 166, 17, 1, 10)
    cells.rect(8, 169, 15, 9, 9)
    cells.rect(8, 169, 2, 9, 10)
    cells.rect(19, 169, 4, 9, 8)
    cells.rect(7, 178, 18, 1, 1)
    cells.rect(8, 177, 15, 1, 8)
    for leaf in leaves {
      for step in 0...66 {
        let part = Double(step) * 0.015
        let x = 15 + leaf.bend * part * part
        let y = 166 - leaf.height * (part * 1.25 - part * part * 0.25)
        let width = sin(min(part * 1.15 + 0.12, 1) * .pi) * leaf.width + 0.3
        let (left, right) = (ChillCells.cell(x - width), ChillCells.cell(x + width))
        for column in left...max(right, left) {
          let color = column == left ? leaf.edge : column == right && width > 1 ? 4 : 14
          cells.set(column, ChillCells.cell(y), color)
        }
      }
    }
  }
}
