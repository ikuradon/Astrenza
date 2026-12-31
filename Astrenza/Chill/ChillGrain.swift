import Foundation

/// Accidents that are the same ones every time: what makes stones, clouds and flames of numbers.
enum ChillGrain {
  /// Ordered dithering, four by four: -0.5 to 0.5.
  private static let steps = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 - 0.5 }

  static func dither(_ x: Int, _ y: Int) -> Double { steps[(y & 3) * 4 + (x & 3)] }

  /// 0 to 1 for up to three numbers.
  static func hash(_ x: Int, _ y: Int = 0, _ other: Int = 0) -> Double {
    func bits(_ number: Int) -> UInt32 { UInt32(truncatingIfNeeded: number) }
    var number = bits(x) &* 374_761_393 &+ bits(y) &* 668_265_263 &+ bits(other) &* 1_440_662_683
    number = (number ^ number >> 13) &* 1_274_126_177
    number = (number ^ number >> 15) &* 1_911_520_717
    return Double(number ^ number >> 16) / 4_294_967_296
  }

  /// `hash` without steps between whole numbers. `row`: another one of them.
  static func noise(_ x: Double, _ row: Int = 0) -> Double {
    let column = floor(x)
    let start = Int(column)
    return eased(x - column).mix(hash(start, row, 7), hash(start + 1, row, 7))
  }

  /// `noise` over a plane.
  static func field(_ x: Double, _ y: Double, _ sheet: Int = 0) -> Double {
    let (left, top) = (floor(x), floor(y))
    let (column, row) = (Int(left), Int(top))
    let (across, down) = (eased(x - left), eased(y - top))
    return down.mix(
      across.mix(hash(column, row, sheet), hash(column + 1, row, sheet)),
      across.mix(hash(column, row + 1, sheet), hash(column + 1, row + 1, sheet)))
  }

  /// Three fields, each finer than the one before.
  static func clouds(_ x: Double, _ y: Double, _ sheet: Int = 0) -> Double {
    field(x, y, sheet) * 0.6 + field(x * 2.1, y * 2.1, sheet + 1) * 0.28 + field(x * 4.3, y * 4.3, sheet + 2) * 0.12
  }

  private static func eased(_ part: Double) -> Double { part * part * (3 - 2 * part) }
}

/// Dice that fall the same way for the same seed.
struct ChillDice: Sendable {
  private var seed: UInt32

  init(seed: UInt32) { self.seed = seed }

  /// 0 to 1.
  mutating func roll() -> Double {
    seed &+= 0x6D2B_79F5
    var number = (seed ^ seed >> 15) &* (1 | seed)
    number = (number &+ (number ^ number >> 7) &* (61 | number)) ^ number
    return Double(number ^ number >> 14) / 4_294_967_296
  }

  /// `low` to `low + width`.
  mutating func roll(_ low: Double, _ width: Double) -> Double { low + roll() * width }
}
