/// The pixels a banner is drawn on, 5:3. The lowest 120 rows are a banner of 3:1, and what the picture is about; above
/// them is more sky, for a banner that goes on under the status bar.
struct Strip {
  static let width = 360
  static let height = 216

  private var pixels: [Color]

  init(_ color: Color) { pixels = Array(repeating: color, count: Self.width * Self.height) }

  subscript(_ x: Int, _ y: Int) -> Color {
    get { pixels[y * Self.width + x] }
    set { pixels[y * Self.width + x] = newValue }
  }

  static func holds(_ x: Int, _ y: Int) -> Bool { 0..<width ~= x && 0..<height ~= y }

  /// `color` over what is there, `share` of it.
  mutating func blend(_ x: Int, _ y: Int, _ color: Color, _ share: Double) {
    self[x, y] = self[x, y].mixed(with: color, share)
  }

  var picture: BannerPicture {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(pixels.count * 4)
    for color in pixels { bytes += [color.red, color.green, color.blue, 255] }
    return BannerPicture(width: Self.width, height: Self.height, pixels: bytes)
  }
}

/// Which of `count` flat steps `value` (0 to 1) is in. Where two of them meet, dots of both mix, over `soft` of a step.
func stepped(_ value: Double, _ count: Int, _ x: Int, _ y: Int, soft: Double = 0.5) -> Int {
  let place = min(1, max(0, value)) * Double(count - 1)
  let step = place.rounded(.down)
  let share = (place - step - 0.5) / soft + 0.5
  return min(count - 1, Int(step) + (share > dither[(y & 3) * 4 + (x & 3)] ? 1 : 0))
}

/// Bayer's four by four, 0 to 1.
private let dither = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { (Double($0) + 0.5) / 16 }

extension Color {
  init(red: UInt8, green: UInt8, blue: UInt8) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  func mixed(with other: Color, _ share: Double) -> Color {
    let share = min(1, max(0, share))
    func part(_ mine: UInt8, _ its: UInt8) -> UInt8 {
      UInt8((Double(mine) + (Double(its) - Double(mine)) * share).rounded())
    }
    return Color(red: part(red, other.red), green: part(green, other.green), blue: part(blue, other.blue))
  }

  var hue: Double { parts.hue }

  private struct Parts {
    var hue = 0.0
    var saturation = 0.0
    var brightness: Double
  }

  /// What `init(hue:saturation:brightness:)` makes a colour of.
  private var parts: Parts {
    let (red, green, blue) = (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
    let high = max(red, green, blue)
    let span = high - min(red, green, blue)
    guard span > 0 else { return Parts(brightness: high * 100) }
    let sixth =
      switch high {
      case red: (green - blue) / span
      case green: (blue - red) / span + 2
      default: (red - green) / span + 4
      }
    return Parts(hue: Self.wrapped(sixth * 60), saturation: span / high * 100, brightness: high * 100)
  }

  /// Darker, and nearer to blue, the way shadows turn; above 1 lighter.
  func shaded(_ light: Double) -> Color {
    var parts = parts
    let turn = max(0, 1 - light) * 30
    if 240 - turn <= parts.hue, parts.hue <= 240 + turn {
      parts.hue = 240
    } else {
      parts.hue += 60 < parts.hue && parts.hue < 225 ? turn : -turn
    }
    parts.saturation *= 1 + (1 - light) * (light > 1 ? 0.5 : 0.12)
    return Color(hue: parts.hue, saturation: parts.saturation, brightness: parts.brightness * light)
  }
}

extension Noise {
  /// -1 to 1, `count` times as fine and half as strong each time.
  func value(_ x: Double, _ y: Double, _ depth: Double, octaves count: Int) -> Double {
    var (sum, strengths, strength, scale) = (0.0, 0.0, 1.0, 1.0)
    for _ in 0..<count {
      sum += strength * value(x * scale, y * scale, depth * scale)
      strengths += strength
      strength *= 0.5
      scale *= 2
    }
    return sum / strengths
  }

  /// A line through the noise, -1 to 1. Every `lane` has one of its own.
  func line(_ x: Double, _ lane: Double, octaves count: Int) -> Double {
    var (sum, strengths, strength, scale) = (0.0, 0.0, 1.0, 1.0)
    for _ in 0..<count {
      sum += strength * value(x * scale, lane, 7.5)
      strengths += strength
      strength *= 0.5
      scale *= 2
    }
    return sum / strengths
  }

  /// As a line, but with sharp tops, 0 to 1.
  func ridge(_ x: Double, _ lane: Double, octaves count: Int) -> Double {
    var (sum, strengths, strength, scale) = (0.0, 0.0, 1.0, 1.0)
    for _ in 0..<count {
      sum += strength * (1 - abs(value(x * scale, lane, 3.5)))
      strengths += strength
      strength *= 0.45
      scale *= 2.1
    }
    return sum / strengths
  }
}
