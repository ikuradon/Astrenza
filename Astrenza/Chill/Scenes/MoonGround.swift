import Foundation

/// The colours of the far side of the moon: its greys, and those of the app's planet.
enum MoonInk {
  static let colors: [UInt32] = [
    0x05050F, 0x0F0E24, 0x1D1B3B, 0x312D57, 0x4E487A, 0x7A72A3, 0xAAA3CA, 0xDCD7EE, 0xFFFAFF, 0xF5706D, 0xFFB871,
    0xFFF1DE, 0x843480, 0xC04E92, 0xBF4B74, 0xA39DFF,
  ]
}

/// The ground of the moon, with its pits, its stones and the way somebody came.
enum MoonGround {
  static let sky = 146

  /// Where the ground begins in a column.
  static func edge(_ x: Double) -> Double {
    let bow = pow((x - 46) / 49, 2) * 7
    return Double(sky) + bow - 2.2 * ChillGrain.noise(x * 0.09, 4) - 1.4 * ChillGrain.noise(x * 0.31, 5)
  }

  private struct Pit {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
      (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }
  }

  private static let pits = [
    Pit(20, 158, 9, 2.6), Pit(74, 156, 12, 3), Pit(50, 153, 5, 1.3), Pit(88, 171, 13, 4.4), Pit(9, 176, 12, 4.4),
    Pit(60, 168, 6, 2), Pit(30, 200, 15, 6), Pit(84, 199, 9, 3.6), Pit(38, 164, 3.4, 1.2), Pit(70, 184, 4, 1.7),
  ]
  /// From the nearest to the farthest.
  private static let feet = [
    ChillSprite(".##.", "####", "####", ".oo.", ".##.", ".##.", ".ll."), ChillSprite(".##", "###", ".oo", ".##", ".ll"),
    ChillSprite("##", "##", "ll"),
  ]

  static func draw(on cells: ChillCells) {
    for x in 0..<ChillCells.columns {
      let edge = edge(Double(x))
      for y in Int(ceil(edge))..<ChillCells.rows {
        let isEdge = Double(y) < edge + 1
        cells.set(x, y, isEdge ? 7 : ChillCells.step(light(x, y), of: [2, 3, 4, 5, 6, 7], x, y, edge: 0.22))
      }
    }
    for number in 0..<46 { drawStone(number, on: cells) }
    // A left foot, a right foot.
    for step in 0..<10 {
      let near = 1 - Double(step) / 9
      let side = (step.isMultiple(of: 2) ? -1.0 : 1) * (1.4 + near * 3.4)
      let x = ChillCells.cell(41 + 24 * near + sin(near * 4.2) * 5 * near + side)
      let y = ChillCells.cell(165 + 40 * pow(near, 1.35))
      cells.draw(feet[near > 0.6 ? 0 : near > 0.25 ? 1 : 2], x - 2, y - 2, ["#": 2, "o": 3, "l": 6])
    }
  }

  private static func light(_ x: Int, _ y: Int) -> Double {
    let (across, down) = (Double(x), Double(y))
    let near = (down - Double(sky)) / Double(ChillCells.rows - sky)
    let far = 1 / (0.1 + max(near, 0))
    let ground =
      ChillGrain.clouds(across * 0.02 * far + far * 3, far * 2.2, 7) * 0.62
      + ChillGrain.field(across * 0.12, down * 0.3, 3) * 0.25
    var light = 0.55 + ground * 0.55 - near * 0.34 - abs(across - 44) * 0.0022
    for pit in pits {
      let (aside, below) = ((across - pit.x) / pit.width, (down - pit.y) / pit.height)
      let out = hypot(aside, below)
      if out < 0.84 {
        light = 0.28 + 0.4 * (aside * 0.75 + below * 0.5).part(-0.5, 0.9) - near * 0.12
      } else if out < 1.06 {
        light = 0.62 - aside * 0.28 - below * 0.12 - near * 0.2
      } else if out < 1.35, aside > 0 {
        light -= 0.07
      }
    }
    return light
  }

  private static func drawStone(_ number: Int, on cells: ChillCells) {
    let y = 150 + pow(ChillGrain.hash(number, 21), 0.8) * 60
    let x = ChillGrain.hash(number, 22) * Double(ChillCells.columns)
    guard y > edge(x) + 3 else { return }
    cells.put(x, y, y > 180 ? 5 : 7)
    cells.put(x + 1, y, 2)
    guard y > 184 else { return }
    cells.put(x, y + 1, 4)
    cells.put(x + 1, y + 1, 2)
    cells.put(x - 1, y, 6)
  }
}
