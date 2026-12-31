import Foundation

/// A quiet picture that goes on by itself, a frame at a time. It knows no clock and no screen.
protocol ChillScene {
  /// One frame on. `surprise`: for how many frames its surprise has been going on.
  mutating func step(_ frame: Int, _ surprise: Int?)
  /// The whole picture.
  mutating func draw(on cells: ChillCells, _ frame: Int, _ surprise: Int?)
  /// The time, in its place in the scene.
  func drawClock(_ time: String, on cells: ChillCells)
}

/// One of the scenes of chill mode. One more is one more entry in `all`.
struct ChillKind: Identifiable, Sendable {
  let name: String
  let title: LocalizedStringResource
  /// As 0xRRGGBB, the darkest first: sixteen of them.
  let colors: [UInt32]
  /// What comes now and then, and for how many frames.
  let surprise: AppSurprise
  let lasts: Int
  /// For how many frames it has been going on when it is first seen.
  let start: Int
  let band: Band
  /// The column and the row in the middle of its little picture.
  let middle: (x: Int, y: Int)
  let make: @Sendable (ChillDice) -> any ChillScene

  /// Where a post drifts by.
  struct Band: Sendable {
    /// Its first row, when it is as high as a short post.
    let top: Int
    /// The colour of its edge.
    let edge: UInt8
    /// The colours of the small planet that stands for the one who wrote it.
    let planets: [[UInt8]]
  }

  var id: String { name }

  static let all = [rain, fire, moon]
}

extension ChillKind {
  static let rain = ChillKind(
    name: "rain", title: "Rainy window", colors: RainInk.colors, surprise: .fingerDrawing, lasts: 150, start: 400,
    band: Band(top: 27, edge: 4, planets: [[10, 11, 9], [6, 7, 14], [13, 11, 12]]), middle: (49, 126)
  ) { RainScene($0) }

  static let fire = ChillKind(
    name: "fire", title: "Fireplace", colors: FireInk.colors, surprise: .marshmallow, lasts: 130, start: 300,
    band: Band(top: 189, edge: 4, planets: [[9, 10, 8], [14, 15, 13], [7, 12, 6]]), middle: (49, 122)
  ) { FireScene($0) }

  static let moon = ChillKind(
    name: "moon", title: "The far side of the moon", colors: MoonInk.colors, surprise: .rabbit, lasts: 210, start: 150,
    band: Band(top: 186, edge: 6, planets: [[9, 10, 11], [15, 7, 5], [13, 14, 9]]), middle: (47, 130)
  ) { MoonScene($0) }
}
