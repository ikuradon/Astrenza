/// What a picture's box can use before the picture is there: from the picture as it loaded before, or from the user's
/// preview server, which nobody has to believe more than a page.
public struct PictureFacts: Hashable, Sendable {
  public let size: PictureSize
  /// What the box draws until the picture is there.
  public let blurhash: Blurhash?

  public init(size: PictureSize, blurhash: Blurhash? = nil) {
    self.size = size
    self.blurhash = blurhash
  }
}

/// A picture's size in pixels, as a page states it or as its decoded picture has it. Both sides are within `sides`.
public struct PictureSize: Hashable, Sendable {
  public let width: Int
  public let height: Int

  /// The sides a size may have: a page's numbers and a decoded picture's are untrusted, and a zero side has no aspect.
  public static let sides = 1...100_000

  /// `nil` unless both sides are within `sides`.
  public init?(width: Int, height: Int) {
    guard Self.sides.contains(width), Self.sides.contains(height) else { return nil }
    self.width = width
    self.height = height
  }

  /// A decoded picture's size, scaled down at its aspect until both sides are within `sides` (a picture may be 64
  /// million pixels long and one high); `nil` for a side that is not positive.
  public init?(scaling width: Int, _ height: Int) {
    guard width > 0, height > 0 else { return nil }
    let longer = max(width, height)
    guard longer > Self.sides.upperBound else {
      self.init(width: width, height: height)
      return
    }
    let scale = Double(Self.sides.upperBound) / Double(longer)
    self.init(
      width: max(1, min(Self.sides.upperBound, Int((Double(width) * scale).rounded()))),
      height: max(1, min(Self.sides.upperBound, Int((Double(height) * scale).rounded()))))
  }

  /// A side written in a page: decimal digits only (surrounding whitespace allowed), at most six of them.
  static func side(_ text: String) -> Int? {
    let digits = text.trimmingASCIIWhitespace()
    guard (1...6).contains(digits.utf8.count), digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
      return nil
    }
    return Int(digits)
  }
}
