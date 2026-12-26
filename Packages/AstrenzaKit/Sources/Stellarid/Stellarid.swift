import Foundation

/// A square picture: RGBA, eight bits each, opaque, rows from the top.
public struct PlanetPicture: Equatable, Sendable {
  public let side: Int
  public let pixels: [UInt8]
}

/// A small planet drawn from a text, the same one for the same text: a port of stellarid
/// (https://github.com/ikuradon/stellarid), itself a port of astraea (https://github.com/yurkth/astraea). It draws the
/// pixels stellarid draws, so every random number is taken in stellarid's order, used or not. The noise is
/// simplex-noise's, the stars are placed as poisson-disk-sampling places them, the random numbers are Alea's; their
/// notices are in the app's Settings, under "Licences".
public enum Stellarid {
  /// The picture stellarid makes of `text`: 144 pixels square.
  public static func picture(of text: String) -> PlanetPicture {
    Scene(text).render().square(of: Canvas.height)
  }

  /// The planet of `text` alone, for a round avatar: stellarid's picture cut to the planet and a rim of sky, so that
  /// planets of every size fill their avatar alike.
  public static func avatar(of text: String) -> PlanetPicture {
    let scene = Scene(text)
    return scene.render().square(of: scene.avatar)
  }
}

/// What stellarid makes of a text before it draws.
struct Scene {
  /// The planet's diameter in pixels, 32 to 63.
  let size: Int
  let palette: Palette
  let mode: ColorMode
  /// The planet, and its clouds if it has any.
  let planets: [Planet]
  /// Moons, or the stones of the ring.
  let satellites: [Satellite]
  let hasRing: Bool
  private let stars: [Star]

  /// How many pixels around its middle an avatar shows. Clouds stand two over the surface. Even, like the canvas, so the
  /// planet stays in the middle.
  var avatar: Int { Int((Double(size + 4) * 0.6).rounded(.up)) * 2 }

  private struct Star {
    let place: (x: Double, y: Double)
    let color: Color?
  }

  init(_ text: String) {
    var random = Alea(seed: Self.normalized(text))
    let size = max(random.integer(32, 64), random.integer(32, 64))
    let mode = random.choice(ColorMode.allCases, weights: [15, 10, 6, 4, 1, 6])
    let palette = Palette(mode, &random)
    let surface = random.choice(Surface.allCases, weights: mode.surfaceWeights)
    let weights =
      surface == .gradation ? [random.uniform(1, 4), random.uniform(1, 4), random.uniform(1, 4)] : surface.weights
    // The time a turn takes: the picture stands still, but the number is taken.
    _ = random.next()
    let noise = Noise(seed: random.next())
    var planets = [
      Planet(
        diameter: Int(size), surface: surface, noise: noise, weights: weights, colors: palette.planet,
        backColor: mode == .cavity ? palette.cloud[0] : nil)
    ]
    if mode != .cavity, random.choice([true, false], weights: [4, 1]) {
      let surface = random.choice([Surface.simplex, .domainWarping], weights: [3, 1])
      _ = random.next()
      planets.append(
        Planet(
          diameter: Int(size) + 4, surface: surface, noise: Noise(seed: random.next()), weights: [2, 3, 3],
          colors: [palette.cloud[0], nil, palette.cloud[0]], backColor: palette.cloud[1]))
    }

    let ring = random.choice([true, false], weights: [1, 5])
    let count = ring ? random.uniform(2, 4) * size : random.integer(1, 6)
    satellites = (0..<Int(count.rounded(.up))).map { _ in
      Satellite(size: size, inRing: ring, colors: palette.satellite, &random)
    }
    stars = StarPlaces.filled(width: Double(Canvas.width), height: Double(Canvas.height), &random).map {
      Star(place: $0, color: random.choice([palette.star[0], palette.star[1], nil], weights: [3, 6, 2]))
    }
    self.size = Int(size)
    self.palette = palette
    self.mode = mode
    self.planets = planets
    hasRing = ring
  }

  /// As stellarid seeds itself: everything but ASCII letters, digits and "_" is "?" (a space is "_"), in capitals.
  static func normalized(_ text: String) -> [UInt16] {
    text.utf16.map { unit in
      switch unit {
      case 97...122: unit - 32
      case 48...57, 65...90, 95: unit
      case 32: 95
      default: 63
      }
    }
  }

  func render() -> Canvas {
    var canvas = Canvas(palette.background)
    for star in stars { canvas.set(star.place.x, star.place.y, star.color) }
    for satellite in satellites.reversed() where !satellite.isInFront { satellite.draw(on: &canvas) }
    for planet in planets.reversed() { planet.drawBack(on: &canvas) }
    for planet in planets { planet.drawFront(on: &canvas) }
    for satellite in satellites where satellite.isInFront { satellite.draw(on: &canvas) }
    return canvas
  }
}

/// The pixels a scene is drawn on.
struct Canvas {
  static let width = 192
  static let height = 144

  private var pixels: [UInt8] = []

  init(_ background: Color) {
    pixels.reserveCapacity(Self.width * Self.height * 4)
    for _ in 0..<(Self.width * Self.height) { pixels += [background.red, background.green, background.blue, 255] }
  }

  mutating func set(_ x: Double, _ y: Double, _ color: Color?) {
    let column = Int(x.rounded(.down))
    let row = Int(y.rounded(.down))
    guard let color, 0..<Self.width ~= column, 0..<Self.height ~= row else { return }
    let index = (row * Self.width + column) * 4
    pixels[index] = color.red
    pixels[index + 1] = color.green
    pixels[index + 2] = color.blue
  }

  /// The square in the middle.
  func square(of side: Int) -> PlanetPicture {
    let left = (Self.width - side) / 2
    let top = (Self.height - side) / 2
    let rows = (top..<(top + side)).map { row in
      pixels[((row * Self.width + left) * 4)..<((row * Self.width + left + side) * 4)]
    }
    return PlanetPicture(side: side, pixels: Array(rows.joined()))
  }
}
