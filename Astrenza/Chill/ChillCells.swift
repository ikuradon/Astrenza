import Foundation

/// The picture of a scene (docs/spec.md, "Chill mode"): 98 by 212 cells, each the number of one of the scene's own
/// sixteen colours, so more of them cannot happen. A class over plain memory, since what a cell becomes often hangs on
/// what it was.
final class ChillCells {
  static let columns = 98
  static let rows = 212
  static let count = columns * rows
  /// Nothing is drawn there, on a sheet that is laid over others.
  static let clear: UInt8 = 255

  let cells = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count)

  init(_ color: UInt8 = 0) { cells.initialize(repeating: color) }

  /// A sheet with what `draw` puts there.
  static func sheet(_ draw: (ChillCells) -> Void) -> ChillCells {
    let sheet = ChillCells(clear)
    draw(sheet)
    return sheet
  }

  deinit { cells.deallocate() }

  // MARK: - A cell

  /// The nearest cell of a place.
  static func cell(_ place: Double) -> Int { Int(floor(place + 0.5)) }

  static func index(_ x: Int, _ y: Int) -> Int { y * columns + x }

  /// One outside is left out.
  func set(_ x: Int, _ y: Int, _ color: UInt8) {
    guard x >= 0, x < Self.columns, y >= 0, y < Self.rows else { return }
    cells[y * Self.columns + x] = color
  }

  func put(_ x: Double, _ y: Double, _ color: UInt8) { set(Self.cell(x), Self.cell(y), color) }

  /// The colour there; outside, that of the nearest edge.
  func see(_ x: Int, _ y: Int) -> UInt8 {
    cells[min(max(y, 0), Self.rows - 1) * Self.columns + min(max(x, 0), Self.columns - 1)]
  }

  func see(_ x: Double, _ y: Double) -> UInt8 { see(Self.cell(x), Self.cell(y)) }

  // MARK: - Shapes

  func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ color: UInt8) {
    let (left, right) = (max(x, 0), min(x + width, Self.columns))
    guard left < right else { return }
    for row in max(y, 0)..<max(min(y + height, Self.rows), max(y, 0)) {
      for column in left..<right { cells[row * Self.columns + column] = color }
    }
  }

  /// A place in an oval: from its middle, -1 to 1, and as a cell.
  struct Spot {
    let across: Double
    let down: Double
    /// How far out, squared: 0 to 1.
    let out: Double
    let x: Int
    let y: Int

    var dither: Double { ChillGrain.dither(x, y) }
  }

  /// Colours the cells of an oval as `color` says; nil leaves one as it is.
  func oval(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: (Spot) -> UInt8?) {
    guard width > 0, height > 0 else { return }
    for row in stride(from: Int(ceil(y - height)), through: Int(floor(y + height)), by: 1) {
      for column in stride(from: Int(ceil(x - width)), through: Int(floor(x + width)), by: 1) {
        let (across, down) = ((Double(column) - x) / width, (Double(row) - y) / height)
        let out = across * across + down * down
        guard out <= 1 else { continue }
        if let color = color(Spot(across: across, down: down, out: out, x: column, y: row)) { set(column, row, color) }
      }
    }
  }

  func oval(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: UInt8) {
    oval(x, y, width, height) { _ in color }
  }

  /// `isFlipped`: left and right changed.
  func draw(_ sprite: ChillSprite, _ x: Int, _ y: Int, _ colors: [Character: UInt8], isFlipped: Bool = false) {
    for (row, signs) in sprite.rows.enumerated() {
      for (column, sign) in (isFlipped ? signs.reversed() : signs).enumerated() {
        if let color = colors[sign] { set(x + column, y + row, color) }
      }
    }
  }

  /// Lays `sheet` over everything.
  func lay(_ sheet: ChillCells) {
    for index in 0..<Self.count where sheet.cells[index] != Self.clear { cells[index] = sheet.cells[index] }
  }

  func copy(_ other: ChillCells) { _ = cells.update(fromContentsOf: other.cells) }

  /// The step of `ramp` for a light of 0 to 1, with a dithered edge of this width between two steps.
  static func step(_ light: Double, of ramp: [UInt8], _ x: Int, _ y: Int, edge: Double) -> UInt8 {
    let step = Int(floor(light * Double(ramp.count) + ChillGrain.dither(x, y) * edge))
    return ramp[min(max(step, 0), ramp.count - 1)]
  }
}

/// A small picture written down: a sign for each cell, a point for none.
struct ChillSprite: Sendable {
  let rows: [[Character]]

  init(_ rows: String...) { self.rows = rows.map(Array.init) }

  init(rows: [String]) { self.rows = rows.map(Array.init) }

  var width: Int { rows.first?.count ?? 0 }
}

/// The time, in digits of 7 by 11 cells.
enum ChillDigits {
  /// `middle`: the column in the middle of the whole. `under`: the colour of their shadow.
  static func draw(
    _ time: String, on cells: ChillCells, middle: Int, top: Int, _ color: UInt8, under: UInt8? = nil
  ) {
    let sprites = time.compactMap { signs[$0] }
    let width = sprites.reduce(-2) { $0 + $1.width + 2 }
    if let under { draw(sprites, on: cells, middle - width / 2 + 1, top + 1, under) }
    draw(sprites, on: cells, middle - width / 2, top, color)
  }

  private static func draw(_ sprites: [ChillSprite], on cells: ChillCells, _ left: Int, _ top: Int, _ color: UInt8) {
    var x = left
    for sprite in sprites {
      cells.draw(sprite, x, top, ["#": color])
      x += sprite.width + 2
    }
  }

  private static let signs: [Character: ChillSprite] = [
    "0": ".#####. ####### ##...## ##...## ##...## ##...## ##...## ##...## ##...## ####### .#####.",
    "1": "..##... .###... ####... ..##... ..##... ..##... ..##... ..##... ..##... ######. ######.",
    "2": ".#####. ####### ##...## .....## ....### ...###. ..###.. .###... ###.... ####### #######",
    "3": ".#####. ####### ##...## .....## ..####. ..####. .....## .....## ##...## ####### .#####.",
    "4": "....### ...#### ..##.## .##..## ##...## ##...## ####### ####### .....## .....## .....##",
    "5": "####### ####### ##..... ##..... ######. ####### .....## .....## ##...## ####### .#####.",
    "6": ".#####. ####### ##...## ##..... ######. ####### ##...## ##...## ##...## ####### .#####.",
    "7": "####### ####### .....## ....### ....##. ...###. ...##.. ..###.. ..##... ..##... ..##...",
    "8": ".#####. ####### ##...## ##...## .#####. .#####. ##...## ##...## ##...## ####### .#####.",
    "9": ".#####. ####### ##...## ##...## ##...## ####### .###### .....## ##...## ####### .#####.",
    ":": ".. .. ## ## .. .. .. ## ## .. ..",
  ].mapValues { ChillSprite(rows: $0.split(separator: " ").map(String.init)) }
}
