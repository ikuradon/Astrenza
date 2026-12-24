import Foundation

/// A blurred picture in a few characters, which a post's `imeta` can carry (NIP-92): a box draws it until its picture is
/// there. Written from the algorithm's description (https://github.com/woltapp/blurhash/blob/master/Algorithm.md): the
/// picture as a sum of cosine waves, one to nine across and down, in linear light, each colour in digits of base 83.
public struct Blurhash: Hashable, Sendable {
  public let text: String

  /// Six characters, and two more for each wave after the first: nine by nine waves at most.
  static let maximumLength = 166
  private static let digits = Array(
    ("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" + "#$%*+,-.:;=?@[]^_{|}~").utf8)

  /// An event's text is untrusted: `nil` unless all of it are digits of base 83 and it is as long as its first one says.
  public init?(_ text: String) {
    guard (6...Self.maximumLength).contains(text.utf8.count), let values = Self.values(text),
      let waves = Self.waves(values[0]), values.count == 4 + 2 * waves.across * waves.down
    else { return nil }
    self.text = text
  }

  // MARK: Drawing

  /// The blurred picture, `width` by `height` pixels in sRGB: four bytes each (red, green, blue and 255), row by row from
  /// the top left. It has no detail to lose: a few dozen pixels, drawn scaled up, are enough.
  public func pixels(width: Int, height: Int) -> [UInt8] {
    guard width > 0, height > 0, let values = Self.values(text), let waves = Self.waves(values[0]) else { return [] }
    let colours = Self.colours(values)
    let across = Self.cosines(waves.across, over: width)
    let down = Self.cosines(waves.down, over: height)
    var pixels: [UInt8] = []
    pixels.reserveCapacity(width * height * 4)
    for y in 0..<height {
      // The waves down are the same for the whole row: added up once for each wave across.
      let row = (0..<waves.across).map { wave in
        (0..<waves.down).reduce(into: SIMD3<Float>.zero) { $0 += colours[$1 * waves.across + wave] * down[$1][y] }
      }
      for x in 0..<width {
        var colour = SIMD3<Float>.zero
        for wave in 0..<waves.across { colour += row[wave] * across[wave][x] }
        pixels += [Self.encoded(colour.x), Self.encoded(colour.y), Self.encoded(colour.z), 255]
      }
    }
    return pixels
  }

  /// The colour of each wave, those across first.
  private static func colours(_ values: [Int]) -> [SIMD3<Float>] {
    let average = number(values[2..<6])
    let largest = Float(values[1] + 1) / 166
    let first = SIMD3(linear[min(average >> 16, 255)], linear[average >> 8 & 255], linear[average & 255])
    return [first]
      + stride(from: 6, to: values.count, by: 2).map { index in
        let value = number(values[index..<index + 2])
        return SIMD3(value / 361, value / 19 % 19, value % 19).map { step in
          let part = Float(step - 9) / 9
          return part * abs(part) * largest
        }
      }
  }

  // MARK: Making one

  /// Of a picture given as `pixels(width:height:)` gives one: four waves along its longer side and three along the other.
  /// The caller scales it down first, which changes nothing that is left of it. `nil` when the bytes are not those of
  /// such a picture.
  public init?(pixels: [UInt8], width: Int, height: Int) {
    guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
    let waves = width >= height ? (across: 4, down: 3) : (across: 3, down: 4)
    let across = Self.cosines(waves.across, over: width)
    let down = Self.cosines(waves.down, over: height)
    var colours = [SIMD3<Float>](repeating: .zero, count: waves.across * waves.down)
    for y in 0..<height {
      for x in 0..<width {
        let start = (y * width + x) * 4
        let colour = SIMD3(
          Self.linear[Int(pixels[start])], Self.linear[Int(pixels[start + 1])], Self.linear[Int(pixels[start + 2])])
        for index in colours.indices {
          let (row, column) = index.quotientAndRemainder(dividingBy: waves.across)
          colours[index] += colour * (across[column][x] * down[row][y])
        }
      }
    }
    let count = Float(width * height)
    for index in colours.indices { colours[index] *= (index == 0 ? 1 : 2) / count }

    let others = colours.dropFirst()
    let largest = others.map { max(abs($0.x), abs($0.y), abs($0.z)) }.max() ?? 0
    let step = min(max(Int(largest * 166 - 0.5), 0), 82)
    let average = colours[0].map { Int(Self.encoded($0)) }
    var text = Self.text(waves.across - 1 + (waves.down - 1) * 9, length: 1) + Self.text(step, length: 1)
    text += Self.text(average.x << 16 | average.y << 8 | average.z, length: 4)
    for colour in others {
      let steps = colour.map { value in
        let part = value / (Float(step + 1) / 166)
        return min(max(Int((part < 0 ? -1 : 1) * abs(part).squareRoot() * 9 + 9.5), 0), 18)
      }
      text += Self.text((steps.x * 19 + steps.y) * 19 + steps.z, length: 2)
    }
    self.text = text
  }

  // MARK: Digits, waves and light

  private static func values(_ text: String) -> [Int]? {
    let values = text.utf8.compactMap { digits.firstIndex(of: $0) }
    return values.count == text.utf8.count ? values : nil
  }

  private static func number(_ values: ArraySlice<Int>) -> Int { values.reduce(0) { $0 * 83 + $1 } }

  private static func text(_ number: Int, length: Int) -> String {
    var (rest, text) = (number, "")
    for _ in 0..<length {
      text = String(UnicodeScalar(digits[rest % 83])) + text
      rest /= 83
    }
    return text
  }

  private static func waves(_ first: Int) -> (across: Int, down: Int)? {
    first < 81 ? (first % 9 + 1, first / 9 + 1) : nil
  }

  /// For each wave its height at the middle of every one of `count` pixels.
  private static func cosines(_ waves: Int, over count: Int) -> [[Float]] {
    (0..<waves).map { wave in
      (0..<count).map { cos(Float.pi * Float(wave) * (Float($0) + 0.5) / Float(count)) }
    }
  }

  /// The light of each value of an sRGB byte.
  private static let linear = (0...255).map { value -> Float in
    let value = Float(value) / 255
    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
  }

  private static func encoded(_ light: Float) -> UInt8 {
    let light = min(max(light, 0), 1)
    return UInt8((light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055) * 255 + 0.5)
  }
}

extension SIMD3 {
  fileprivate func map<Other>(_ change: (Scalar) -> Other) -> SIMD3<Other> {
    SIMD3<Other>(change(x), change(y), change(z))
  }
}
