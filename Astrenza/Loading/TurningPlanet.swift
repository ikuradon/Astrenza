import CoreGraphics
import Foundation

/// The planet of the app's icon, turning: every face it shows on the way round, side by side in one small picture, a
/// pixel for each of its cells. Made once, of the rows below; nothing of it is a file.
enum TurningPlanet {
  /// Its width and height, in cells.
  static let side = 17
  /// The faces of a whole turn: the near side is as wide as the planet, and so is the far one.
  static let faces = side * 2

  /// The faces from left to right; nil only without memory for some 40 KB.
  static let strip: CGImage? = {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(pixels) as CFData)
    else { return nil }
    return CGImage(
      width: side * faces, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * faces * 4,
      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }()

  /// One cell of the planet, from its upper left corner.
  struct Cell {
    let column: Int
    let line: Int
    let color: CGColor
  }

  /// The cells of every face, for a drawing that takes the planet apart or that a finger moves.
  static let cells: [[Cell]] = {
    let all = pixels
    return (0..<faces).map { face in
      (0..<side * side).compactMap { place in
        let (line, column) = place.quotientAndRemainder(dividingBy: side)
        let index = (line * side * faces + face * side + column) * 4
        guard all[index + 3] > 0 else { return nil }
        let parts = all[index..<index + 3].map { CGFloat($0) / 255 }
        return Cell(
          column: column, line: line, color: CGColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1))
      }
    }
  }()

  /// A row of the icon's planet: its cells, and how many of them, from the right, lie in the shade. The surface turns
  /// and the shade stays.
  struct Row {
    let cells: [Ground]
    let shaded: Int

    init(_ cells: String, shaded: Int = 0) {
      (self.cells, self.shaded) = (cells.compactMap(Ground.init), shaded)
    }
  }

  enum Ground: Character {
    case band = "b"
    case sand = "s"
    case cloud = "c"

    var color: UInt32 {
      switch self {
      case .band: 0xF5706D
      case .sand: 0xFFB871
      case .cloud: 0xFFF1DE
      }
    }

    var shade: UInt32 {
      switch self {
      case .band: 0x843480
      case .sand: 0xC04E92
      case .cloud: 0xBF4B74
      }
    }
  }

  static let rows = [
    Row("bbbbb"),
    Row("bbbbbbsss"),
    Row("bbbbsssssss"),
    Row("bbbsscccssbbb"),
    Row("bsssccccsbbbbbs"),
    Row("ssssccbbbbbssss"),
    Row("sscccbbbbbsscccss"),
    Row("ssbbbbbsssccccsss", shaded: 2),
    Row("bbbbbssssssssssss", shaded: 5),
    Row("bbsssssssssssssbb", shaded: 7),
    Row("ssssssssssssssbcc", shaded: 10),
    Row("sssssssssssbccb", shaded: 11),
    Row("sssssssssbcbbbb", shaded: 14),
    Row("sssssbccbsbbb", shaded: 13),
    Row("ssccbssbbbb", shaded: 11),
    Row("cssbbbbbb", shaded: 9),
    Row("bbbbb", shaded: 5),
  ]

  /// The ground at 0 to 16 across a row of a face. The far side is the near one in the mirror, so the bands run round
  /// the planet, up on this side and down on that.
  static func ground(_ line: Int, _ across: Int, face: Int) -> Ground {
    let (cells, place) = (rows[line].cells, (across - face % faces + faces) % faces)
    let near = place < side ? place : faces - 1 - place
    return cells[(near * 2 + 1) * cells.count / (side * 2)]
  }

  private static var pixels: [UInt8] {
    var pixels = [UInt8](repeating: 0, count: side * faces * side * 4)
    for (line, row) in rows.enumerated() {
      let width = row.cells.count
      for face in 0..<faces {
        for column in 0..<width {
          // A narrower row shows as much of the surface as a wide one.
          let ground = ground(line, (column * 2 + 1) * side / (width * 2), face: face)
          let color = column >= width - row.shaded ? ground.shade : ground.color
          let index = (line * side * faces + face * side + (side - width) / 2 + column) * 4
          pixels[index] = UInt8(color >> 16 & 0xFF)
          pixels[index + 1] = UInt8(color >> 8 & 0xFF)
          pixels[index + 2] = UInt8(color & 0xFF)
          pixels[index + 3] = 255
        }
      }
    }
    return pixels
  }
}
