import SwiftUI

/// The edge of a picture's box (docs/spec.md, "A post in a list"): round corners, and where a picture that is too long for
/// any box is cut, a soft wave, like the break line of a drawing.
struct PictureOutline: Shape {
  /// The width of such a picture over its height; nil for every other.
  let long: CGFloat?
  let cornerRadius: CGFloat

  func path(in rect: CGRect) -> Path {
    guard let cuts = PictureCuts(long: long, in: rect, cornerRadius: cornerRadius) else {
      return RoundedRectangle(cornerRadius: cornerRadius).path(in: rect)
    }
    return cuts.outline
  }
}

/// The waves of it alone.
struct CutLine: Shape {
  let long: CGFloat
  let cornerRadius: CGFloat

  func path(in rect: CGRect) -> Path { PictureCuts(long: long, in: rect, cornerRadius: cornerRadius)?.waves ?? Path() }
}

/// Where the box cuts the picture: at the top and the bottom, or at both sides.
private struct PictureCuts {
  private static let depth: CGFloat = 3
  /// Of one wave, about: a side has a whole number of them.
  private static let length: CGFloat = 16

  /// A side of the box without its corners, clockwise. `inward`: into the box.
  private struct Side {
    let start: CGPoint
    let end: CGPoint
    let inward: CGVector
    let isCut: Bool
    /// The corner after it.
    let corner: CGPoint
  }

  private let sides: [Side]
  private let radius: CGFloat

  /// Nil when it cuts nothing that is to be shown, or is too small for waves.
  init?(long: CGFloat?, in rect: CGRect, cornerRadius radius: CGFloat) {
    guard let long, min(rect.width, rect.height) > 2 * (radius + Self.depth) else { return nil }
    self.radius = radius
    let isTall = long < rect.width / rect.height
    let (left, right, top, bottom) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    sides = [
      Side(
        start: point(left + radius, top), end: point(right - radius, top), inward: CGVector(dx: 0, dy: 1),
        isCut: isTall, corner: point(right, top)),
      Side(
        start: point(right, top + radius), end: point(right, bottom - radius), inward: CGVector(dx: -1, dy: 0),
        isCut: !isTall, corner: point(right, bottom)),
      Side(
        start: point(right - radius, bottom), end: point(left + radius, bottom), inward: CGVector(dx: 0, dy: -1),
        isCut: isTall, corner: point(left, bottom)),
      Side(
        start: point(left, bottom - radius), end: point(left, top + radius), inward: CGVector(dx: 1, dy: 0),
        isCut: !isTall, corner: point(left, top)),
    ]
  }

  var outline: Path {
    var path = Path()
    path.move(to: sides[0].start)
    for (index, side) in sides.enumerated() {
      if side.isCut { Self.addWaves(along: side, to: &path) } else { path.addLine(to: side.end) }
      path.addArc(tangent1End: side.corner, tangent2End: sides[(index + 1) % sides.count].start, radius: radius)
    }
    path.closeSubpath()
    return path
  }

  var waves: Path {
    var path = Path()
    for side in sides where side.isCut {
      path.move(to: side.start)
      Self.addWaves(along: side, to: &path)
    }
    return path
  }

  /// Whole waves, which begin and end on the box's edge.
  private static func addWaves(along side: Side, to path: inout Path) {
    let (dx, dy) = (side.end.x - side.start.x, side.end.y - side.start.y)
    let halves = max(3, Int((hypot(dx, dy) / length).rounded())) * 2
    /// `way`: how much of the side lies behind it.
    func point(_ way: CGFloat, isIn: Bool) -> CGPoint {
      let depth = isIn ? depth : 0
      return CGPoint(
        x: side.start.x + dx * way / CGFloat(halves) + side.inward.dx * depth,
        y: side.start.y + dy * way / CGFloat(halves) + side.inward.dy * depth)
    }
    for half in 0..<halves {
      let (way, goesIn) = (CGFloat(half), half.isMultiple(of: 2))
      path.addCurve(
        to: point(way + 1, isIn: goesIn), control1: point(way + 0.364, isIn: !goesIn),
        control2: point(way + 0.636, isIn: goesIn))
    }
  }
}
