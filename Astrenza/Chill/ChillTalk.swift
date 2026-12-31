import CoreGraphics
import Foundation

/// What stands on the band over a scene, a frame at a time: first how to end it, then posts, one after the other. Each
/// comes in from the right, stands, and leaves to the left.
struct ChillTalk {
  enum Words: Equatable {
    case howToEnd
    case post(ChillPost)
  }

  private(set) var words: Words? = .howToEnd
  private var age = 0
  private var rests = 0

  private static let comes = 16
  private static let goes = 16
  /// Between two of them.
  private static let pause = 55

  private var stands: Int { words == .howToEnd ? 45 : 78 }

  /// A frame on. `next`: the post that comes then, if there is one.
  mutating func step(_ next: () -> ChillPost?) {
    if words != nil {
      age += 1
      if age >= Self.comes + stands + Self.goes { (words, rests) = (nil, Self.pause) }
    } else {
      rests -= 1
      if rests <= 0, let post = next() { (words, age) = (.post(post), 0) }
    }
  }

  /// Another one, or nothing, without a way there: in a still picture.
  mutating func turn(to post: ChillPost?) { (words, age) = (post.map(Words.post), Self.comes) }

  /// The first column of its band.
  var left: Int {
    let (side, wide) = (Double(ChillBand.side), Double(ChillCells.columns))
    let (since, left) = (Double(age) / Double(Self.comes), Double(age - Self.comes - stands) / Double(Self.goes))
    if since < 1 { return ChillCells.cell(side + (wide + 2) * pow(1 - since, 3)) }
    return left > 0 ? ChillCells.cell(side - (wide + 8) * left * left) : ChillBand.side
  }
}

/// How the picture lies on a screen: it fills it, and what is too much is cut off at its edges, up to a fifth. On a
/// screen of quite another shape, such as a phone on its side, it is there whole, in the middle.
struct ChillPlace: Equatable {
  /// The side of a cell, in points.
  let cell: CGFloat
  let isWhole: Bool
  /// The rows that can be seen.
  let seen: ClosedRange<Int>
  /// The height of the words on the band, in points.
  let words: CGFloat

  init(on screen: CGSize, words: CGFloat) {
    self.words = words
    // SwiftUI asks for a view without any size first.
    let screen = CGSize(width: max(screen.width, 1), height: max(screen.height, 1))
    let (wide, high) = (screen.width / CGFloat(ChillCells.columns), screen.height / CGFloat(ChillCells.rows))
    isWhole = min(wide, high) < max(wide, high) * 0.8
    cell = isWhole ? min(wide, high) : max(wide, high)
    let hidden = max(CGFloat(ChillCells.rows) - screen.height / cell, 0) / 2
    seen = Int(hidden.rounded(.up))...(ChillCells.rows - 1 - Int(hidden.rounded(.up)))
  }

  var size: CGSize {
    CGSize(width: cell * CGFloat(ChillCells.columns), height: cell * CGFloat(ChillCells.rows))
  }

  /// In the upper half of the picture a higher band grows down, in the lower half up.
  func band(_ look: ChillKind.Band) -> ChillBand {
    let rows = max(Int((words / cell).rounded(.up)) + 4, ChillBand.least)
    let top = look.top < ChillCells.rows / 2 ? look.top : look.top + ChillBand.least - rows
    return ChillBand(top: max(min(top, seen.upperBound - 2 - rows), seen.lowerBound + 3), rows: rows)
  }
}
