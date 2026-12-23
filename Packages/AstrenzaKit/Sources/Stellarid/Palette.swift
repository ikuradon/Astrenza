struct Color: Equatable {
  let red: UInt8
  let green: UInt8
  let blue: UInt8

  init(hue: Double, saturation: Double, brightness: Double) {
    let hue = Self.wrapped(hue)
    let strength = min(100, max(0, saturation)) / 100
    let light = min(100, max(0, brightness)) / 100
    let chroma = light * strength
    let middle = chroma * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
    let parts: SIMD3<Double> =
      switch hue {
      case ..<60: [chroma, middle, 0]
      case ..<120: [middle, chroma, 0]
      case ..<180: [0, chroma, middle]
      case ..<240: [0, middle, chroma]
      case ..<300: [middle, 0, chroma]
      default: [chroma, 0, middle]
      }
    let byte = { (part: Double) in UInt8(((part + (light - chroma)) * 255 + 0.5).rounded(.down)) }
    red = byte(parts.x)
    green = byte(parts.y)
    blue = byte(parts.z)
  }

  /// A hue between 0 and 360.
  static func wrapped(_ hue: Double) -> Double {
    (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
  }
}

/// How a planet's colours go together.
enum ColorMode: CaseIterable {
  case analogous
  case complementary
  case splitComplementary
  case triad
  /// Holes, through which the far side shows.
  case cavity
  case earth

  /// How often each `Surface` comes with these colours.
  var surfaceWeights: [Double] {
    switch self {
    case .analogous, .complementary: [3, 1, 2, 1, 2, 2]
    case .splitComplementary, .triad: [3, 0, 2, 0, 0, 2]
    case .cavity, .earth: [3, 0, 2, 0, 0, 0]
    }
  }
}

/// A scene's colours.
struct Palette {
  let background: Color
  let planet: [Color?]
  let cloud: [Color]
  let satellite: [Color]
  let star: [Color]

  /// A colour near these numbers: each is taken from a range around its middle.
  private struct Around {
    let hue: Double
    var hueRange = 10.0
    let saturation: Double
    var saturationRange = 10.0
    let brightness: Double
    var brightnessRange = 10.0

    func color(_ random: inout Alea) -> Color {
      func near(_ middle: Double, _ range: Double) -> Double { random.integer(-range / 2, range / 2) + middle }
      let hue = near(hue, hueRange)
      let saturation = near(saturation, saturationRange)
      return Color(hue: hue, saturation: saturation, brightness: near(brightness, brightnessRange))
    }
  }

  init(_ mode: ColorMode, _ random: inout Alea) {
    let hue = random.integer(0, 360)
    background = Around(
      hue: hue + 180, hueRange: 20, saturation: 15, saturationRange: 0, brightness: 15, brightnessRange: 0
    ).color(&random)
    var cloud = [100.0, 80].map {
      Around(hue: hue, hueRange: 20, saturation: 10, brightness: $0, brightnessRange: 0).color(&random)
    }
    satellite = [
      Around(hue: hue + 45, hueRange: 20, saturation: 30, brightness: 90).color(&random),
      Around(hue: Self.shifted(hue + 45, by: 15), hueRange: 20, saturation: 50, brightness: 70).color(&random),
    ]
    star = [(10.0, 100.0), (20, 40)].map {
      Around(
        hue: hue + 180, hueRange: 20, saturation: $0.0, saturationRange: 0, brightness: $0.1, brightnessRange: 0
      ).color(&random)
    }
    let colors = Self.surface(mode, hue).map { $0.color(&random) }
    planet = mode == .cavity ? [nil, colors[0], nil] : colors
    if mode == .earth {
      cloud = [
        Around(hue: hue, hueRange: 0, saturation: 2, saturationRange: 4, brightness: 98, brightnessRange: 4),
        Around(hue: 0, hueRange: 0, saturation: 0, saturationRange: 0, brightness: 80, brightnessRange: 0),
      ].map { $0.color(&random) }
    }
    self.cloud = cloud
  }

  private static func surface(_ mode: ColorMode, _ hue: Double) -> [Around] {
    let main = Around(hue: hue, saturation: 60, brightness: 90)
    switch mode {
    case .analogous:
      return [
        main, Around(hue: shifted(hue, by: 15), saturation: 65, brightness: 75),
        Around(hue: shifted(hue, by: 30), saturation: 70, brightness: 60),
      ]
    case .complementary:
      return [
        Around(hue: shifted(hue, by: 15), saturation: 60, brightness: 75), main,
        Around(hue: hue + 180, saturation: 60, brightness: 90),
      ]
    case .splitComplementary, .triad:
      let distance = mode == .triad ? 120.0 : 160
      return [
        Around(hue: hue + distance, saturation: 40, brightness: 90), main,
        Around(hue: hue + 360 - distance, saturation: 40, brightness: 90),
      ]
    case .cavity:
      return [main]
    case .earth:
      return [
        Around(hue: 210, saturation: 60, brightness: 85), Around(hue: 200, saturation: 60, brightness: 85),
        Around(hue: 135, saturation: 70, brightness: 90),
      ]
    }
  }

  /// A hue `distance` nearer to blue, the way shadows turn.
  private static func shifted(_ hue: Double, by distance: Double) -> Double {
    let hue = Color.wrapped(hue)
    if 240 - distance <= hue, hue <= 240 + distance { return 240 }
    if 60 < hue, hue < 225 { return hue + distance }
    return Color.wrapped(hue - distance)
  }
}
