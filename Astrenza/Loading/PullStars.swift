import UIKit

/// The stars of the app's icon, round the planet of a pull that goes on far beyond the threshold (docs/spec.md, "Small
/// surprises"): they light up one after the other, and go out with the finger's way back. A picture of how far the list
/// is open and of nothing else, as the drawings of the pull are, whichever of them it lies over.
final class PullStarsView: UIView {
  /// How far the list is open when the first one begins, how much further the next one does, and how long each takes, in
  /// points. The finger goes 215 points for the first on a phone 874 points high and 300 for the last: a third of the
  /// screen, which a thumb can do. With the 100 and 10 points of the first design it was 385.
  enum Way {
    static let first: CGFloat = 100
    static let next: CGFloat = 5
    static let each: CGFloat = 4
  }

  /// Where they stand in the icon, in the planet's cells from its middle, as they light up; the small ones are fainter.
  /// The last one stands a little off its place there, where the orbit goes.
  static let stars = [
    Star(8, -12), Star(-11, -9), Star(12, 8), Star(-15, -5, isSmall: true), Star(4, 12, isSmall: true),
    Star(-2, -13, isSmall: true), Star(-9, 11, isSmall: true),
  ]

  struct Star {
    let place: CGPoint
    let isSmall: Bool

    init(_ column: Int, _ row: Int, isSmall: Bool = false) {
      let cell = LoadingPlanet.Size.regular.cell
      place = CGPoint(x: CGFloat(column) * cell, y: CGFloat(row) * cell)
      self.isSmall = isSmall
    }
  }

  private static let cell = LoadingPlanet.Size.regular.cell
  private static let room = CGSize(width: 72, height: 64)

  private var open: CGFloat = 0
  private var isOnPicture = false

  init() {
    super.init(frame: CGRect(origin: .zero, size: Self.room))
    isOpaque = false
    contentMode = .redraw
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  static func color(isDark: Bool) -> CGColor { (isDark ? LaunchColor.cloud : LaunchColor(0xFF9F4A)).cgColor }

  /// How much of a star is there: 0 before its turn, 1 once it is lit.
  static func part(of star: Int, open: CGFloat) -> CGFloat {
    min(max((open - Way.first - CGFloat(star) * Way.next) / Way.each, 0), 1)
  }

  func show(open: CGFloat, isOnPicture: Bool) {
    // Seldom anybody goes so far: nothing is drawn before.
    let isSeen = open > Way.first
    guard isSeen || self.open > Way.first, (open, isOnPicture) != (self.open, self.isOnPicture) else { return }
    (self.open, self.isOnPicture) = (open, isOnPicture)
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard open > Way.first, let context = UIGraphicsGetCurrentContext() else { return }
    context.setShouldAntialias(false)
    context.translateBy(x: bounds.midX, y: bounds.midY)
    let isDark = isOnPicture || traitCollection.userInterfaceStyle == .dark
    context.setFillColor(Self.color(isDark: isDark))
    for (index, star) in Self.stars.enumerated() {
      let part = Self.part(of: index, open: open)
      guard part > 0 else { continue }
      context.setAlpha((star.isSmall ? isDark ? 0.5 : 0.7 : 1) * min(part * 2, 1))
      context.fill(CGRect(x: star.place.x, y: star.place.y, width: Self.cell, height: Self.cell))
      guard part < 1 else { continue }
      context.setAlpha(1)
      Self.twinkle(at: star.place, part, in: context)
    }
  }

  /// A dot, a plus, a larger one, and back.
  private static func twinkle(at place: CGPoint, _ part: CGFloat, in context: CGContext) {
    let arm = CGFloat([0, 1, 2, 3, 2, 1, 0][Int(part * 7)])
    context.fill(CGRect(x: place.x - arm, y: place.y, width: arm * 2 + 1, height: 1))
    context.fill(CGRect(x: place.x, y: place.y - arm, width: 1, height: arm * 2 + 1))
    if arm > 1 { context.fill(CGRect(x: place.x - 1, y: place.y - 1, width: 3, height: 3)) }
  }
}
