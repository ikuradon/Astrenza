import CoreGraphics
import Foundation

/// A colour as in the sheets of the app's icon: 0xRRGGBB.
struct LaunchColor: Equatable {
  let hex: UInt32

  init(_ hex: UInt32) { self.hex = hex }

  var cgColor: CGColor {
    CGColor(
      srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
      alpha: 1)
  }

  /// With `part` of white in it, or with so much of black when it is below 0: the tones of a drawing in the accent colour.
  func mixed(_ part: Double) -> LaunchColor {
    LaunchColor(
      [16, 8, 0].reduce(UInt32(0)) { sum, shift in
        let byte = Double(hex >> shift & 0xFF)
        return sum << 8 | UInt32((byte + ((part > 0 ? 255 : 0) - byte) * abs(part)).rounded())
      })
  }

  static let band = LaunchColor(0xF5706D)
  static let sand = LaunchColor(0xFFB871)
  static let cloud = LaunchColor(0xFFF1DE)
  static let bandShade = LaunchColor(0x843480)
  static let sandShade = LaunchColor(0xC04E92)
}

/// The moments of a small drawing in cells, a pixel for each, one below the other in a single picture. A moment that
/// looks like the one before it takes no room.
struct LaunchCells {
  let columns: Int
  let rows: Int
  private var pixels: [UInt32] = []
  private(set) var count = 0

  init(columns: Int, rows: Int) { (self.columns, self.rows) = (columns, rows) }

  /// Which picture shows the moment that `draw` draws.
  mutating func add(_ draw: (inout LaunchCells) -> Void) -> Int {
    let size = columns * rows
    pixels.append(contentsOf: repeatElement(0, count: size))
    count += 1
    draw(&self)
    let last = pixels.count - size
    if count > 1, pixels[last...].elementsEqual(pixels[(last - size)..<last]) {
      pixels.removeLast(size)
      count -= 1
    }
    return count - 1
  }

  /// Colours a cell of the moment being drawn; one outside is left out.
  mutating func set(_ column: Int, _ row: Int, _ color: LaunchColor, alpha: Double = 1) {
    guard 0..<columns ~= column, 0..<rows ~= row else { return }
    let part = UInt32((alpha.unit * 255).rounded())
    func byte(_ shift: UInt32) -> UInt32 { (color.hex >> shift & 0xFF) * part / 255 }
    pixels[pixels.count - (rows - row) * columns + column] = part << 24 | byte(0) << 16 | byte(8) << 8 | byte(16)
  }

  /// Nil only without memory.
  var picture: CGImage? {
    let data = pixels.withUnsafeBytes { Data($0) }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: data as CFData)
    else { return nil }
    return CGImage(
      width: columns, height: rows * count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  /// The part of `picture` with one moment.
  func part(_ index: Int) -> CGRect {
    CGRect(x: 0, y: CGFloat(index) / CGFloat(count), width: 1, height: 1 / CGFloat(count))
  }
}
