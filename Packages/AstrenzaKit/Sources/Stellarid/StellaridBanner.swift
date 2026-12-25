/// A picture wider than high: RGBA, eight bits each, opaque, rows from the top.
public struct BannerPicture: Equatable, Sendable {
  public let width: Int
  public let height: Int
  public let pixels: [UInt8]
}

/// A banner for somebody without one, drawn from the text their planet is drawn from (`Stellarid`), the same one for the
/// same text. It is this app's own; stellarid has none.
///
/// Every system draws the same pixels. So no file that draws a banner imports Foundation: its sine, its powers and the
/// like come from each system's own library, which may round the last digit in another way. What is left is Swift's: the
/// four operations, square roots, remainders and roundings, of which IEEE 754 says every digit. Of a `Scene` a banner
/// takes only what the random numbers say, not where a moon or a star stands, which needs the sine.
public enum StellaridBanner {
  /// What somebody sees at night who stands on the planet of `text`. The planet gives the colours, the kind of ground,
  /// the moons, the ring and the clouds, and the seed how all of that lies, so another seed is another place on it.
  public static func landscape(of text: String) -> BannerPicture {
    var landscape = Landscape(on: Scene(text), seed: text)
    return landscape.draw().picture
  }
}
