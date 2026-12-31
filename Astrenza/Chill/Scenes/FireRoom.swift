import Foundation

/// The wall, the bricks and the floor about the fire: how much light each cell gives back, and how much comes to it from
/// either half of the fire.
struct FireRoom {
  static let middle = 49
  static let left = 17
  static let right = 81
  /// The first row under the arch, that of the shelf, and that of the hearth.
  static let top = 88
  static let shelf = 60
  static let floor = 147

  /// What a cell belongs to, as light falls on it.
  private enum Part {
    case wall
    case inside
    case shelf
    case ground
    case rug
    case border
  }

  private(set) var shade = [Double](repeating: 0, count: ChillCells.count)
  private(set) var fromLeft = [Double](repeating: 0, count: ChillCells.count)
  private(set) var fromRight = [Double](repeating: 0, count: ChillCells.count)
  private var parts = [Part](repeating: .wall, count: ChillCells.count)

  /// The opening of the fireplace.
  static func isInside(_ x: Int, _ y: Int) -> Bool {
    x >= left && x < right && y < floor && Double(y) >= Double(top) + arch(x, 32)
  }

  /// How far under its highest row an arch of this width is.
  private static func arch(_ x: Int, _ width: Double) -> Double {
    9 * (1 - sqrt(max(1 - pow((Double(x) + 0.5 - Double(middle)) / width, 2), 0)))
  }

  init() {
    buildWall()
    buildArch()
    buildShelf()
    buildFloor()
    buildRug()
    (fromLeft, fromRight) = (light(from: 36), light(from: 62))
  }

  /// The room in the light of both halves of the fire.
  func draw(on cells: ChillCells, _ left: Double, _ right: Double) {
    for y in 0..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        let index = ChillCells.index(x, y)
        let light = shade[index] * (0.2 + fromLeft[index] * left * 0.62 + fromRight[index] * right * 0.62)
        let part = parts[index]
        let color = ChillCells.step(light, of: FireInk.warm, x, y, edge: part == .inside ? 0.3 : 0.42)
        cells.cells[index] = part == .border && color > 2 ? 14 : color
      }
    }
  }

  private mutating func set(_ x: Int, _ y: Int, _ shade: Double, _ part: Part = .wall) {
    guard 0..<ChillCells.columns ~= x, 0..<ChillCells.rows ~= y else { return }
    self.shade[ChillCells.index(x, y)] = shade
    parts[ChillCells.index(x, y)] = part
  }

  private mutating func buildWall() {
    for y in 0..<Self.shelf {
      for x in 0..<ChillCells.columns {
        let (across, isRow) = ((x + 6) % 12, y % 12 == 4)
        let flower = (across == 0 && isRow ? 0.16 : 0) + (across < 2 && isRow ? 0.07 : 0)
        set(x, y, (x.isMultiple(of: 12) ? 0.32 : 0.42) + flower)
      }
    }
    for y in Self.shelf..<Self.floor {
      for x in 0..<ChillCells.columns {
        let (row, down) = (y - Self.shelf).quotientAndRemainder(dividingBy: 6)
        let (brick, across) = (x + row % 2 * 7).quotientAndRemainder(dividingBy: 14)
        let tone = 0.62 + (ChillGrain.hash(brick, row, 2) - 0.5) * 0.3
        let light =
          if across == 0 || down == 5 {
            0.3
          } else if down == 0 {
            tone + 0.14
          } else if down == 4 || across == 13 {
            tone - 0.1
          } else {
            tone + (ChillGrain.hash(x, y, 3) > 0.93 ? -0.12 : 0)
          }
        set(x, y, light)
      }
    }
  }

  /// The ring of stones about the opening, and the soot in it.
  private mutating func buildArch() {
    for x in (Self.left - 7)..<(Self.right + 7) {
      let up = Double(Self.top - 7) + Self.arch(x, 39)
      for y in (Self.top - 9)..<Self.floor where Double(y) >= up && !Self.isInside(x, y) {
        let isSide = (x < Self.left || x >= Self.right) && y > 97
        let stone = isSide ? (y - 97) / 8 : x / 8 + 20
        let isEdge = isSide ? (y - 97) % 8 == 7 : x.isMultiple(of: 8)
        let tone = 0.8 + (ChillGrain.hash(stone, x < Self.middle ? 1 : 2, 5) - 0.5) * 0.2
        set(x, y, isEdge || Double(y) - up < 1 ? 0.34 : tone)
      }
    }
    for x in Self.left..<Self.right {
      for y in Self.top..<Self.floor where Self.isInside(x, y) {
        let isJoint = (x + y / 7 % 2 * 6).isMultiple(of: 12) || y % 7 == 6
        set(x, y, isJoint ? 0.12 : 0.27, .inside)
      }
    }
  }

  private mutating func buildShelf() {
    for x in 0..<ChillCells.columns {
      set(x, Self.shelf, 0.9, .shelf)
      for y in 1...4 { set(x, Self.shelf + y, 0.5, .shelf) }
      if 3..<(ChillCells.columns - 3) ~= x {
        for y in 5...6 { set(x, Self.shelf + y, 0.85, .shelf) }
        set(x, Self.shelf + 7, 0.25, .shelf)
      }
      if ChillGrain.field(Double(x) * 0.15, 3, 2) > 0.6 { set(x, Self.shelf + 2, 0.4, .shelf) }
    }
  }

  /// The hearth's stone, then boards that come towards us.
  private mutating func buildFloor() {
    for y in Self.floor..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        if y < Self.floor + 5 {
          let stone = 0.72 - (x % 25 == 12 ? 0.3 : 0)
          set(x, y, y == Self.floor + 4 ? 0.4 : y == Self.floor ? 0.95 : stone, .ground)
          continue
        }
        let near = 1 + Double(y - Self.floor) * 0.022
        let place = Double(x - Self.middle) / near + 200
        let board = Foundation.floor(place / 13)
        let grain = ChillGrain.field(place * 0.5, Double(y) * 0.06, Int(board)) > 0.64 ? -0.12 : 0
        let tone = 0.55 + (ChillGrain.hash(Int(board), 7) - 0.5) * 0.2 + grain
        set(x, y, place - board * 13 < 0.8 / near ? 0.2 : tone, .ground)
      }
    }
  }

  private mutating func buildRug() {
    for y in 155..<200 {
      for x in 0..<ChillCells.columns {
        let out = hypot(Double(x - 49) / 48, Double(y - 172) / 17.2)
        guard out < 1 else { continue }
        let light =
          if out > 0.95 {
            0.42
          } else if out > 0.87 {
            0.95
          } else if out > 0.81 {
            0.5
          } else if out > 0.75 {
            0.8
          } else {
            0.62 + (y.isMultiple(of: 2) ? -0.03 : 0.05)
          }
        set(x, y, light, out > 0.81 && out <= 0.87 ? .border : .rug)
      }
    }
  }

  private func light(from middle: Int) -> [Double] {
    var sheet = shade
    for y in 0..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        let down = Double(y - 132) * (y > 132 ? 1.05 : 0.82)
        let far = hypot(Double(x - middle), down)
        var light = 1.25 / (1 + pow(far / 34, 2))
        if y < Self.shelf { light *= 0.5 + 0.5 * Double(y).part(20, Double(Self.shelf)) }
        switch parts[ChillCells.index(x, y)] {
        case .shelf: light *= y > Self.shelf + 4 ? 1.6 : 0.9
        case .inside: light = 1.5 / (1 + pow(far / 17, 2))
        default: break
        }
        if y >= Self.floor, y < Self.floor + 5 { light *= 1.15 }
        sheet[ChillCells.index(x, y)] = light
      }
    }
    return sheet
  }
}

/// The colours of the fireplace.
enum FireInk {
  static let colors: [UInt32] = [
    0x0F0810, 0x1D0F1A, 0x301824, 0x4A222B, 0x6B2F31, 0x933F35, 0xBD5A3B, 0xE58546, 0xC93A2B, 0xF3702A, 0xFFAE3A,
    0xFFDF73, 0xFFF8D2, 0x2C2440, 0x584A72, 0xEAD2BD,
  ]
  /// From the dark to the light of the fire on a wall.
  static let warm: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7]
}
