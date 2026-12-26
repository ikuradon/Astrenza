/// What somebody sees at night who stands on a planet: the sky of its picture with its moons or its ring, and a ground
/// that comes from what covers it. The light falls from the right.
struct Landscape {
  /// The row where the sea ends, and the sky is brightest.
  static let horizon = 156.0

  private let scene: Scene
  private var random: Alea
  private let noise: Noise
  private let night: Color
  private let glow: Color
  /// The column the largest moon stands in.
  private var moon: Int?

  init(on scene: Scene, seed: String) {
    self.scene = scene
    // The seed comes last: Alea mixes the end of its text least, and two kinds of banner are not to look alike.
    random = Alea(seed: Array("landscape ".utf16) + Scene.normalized(seed))
    noise = Noise(seed: random.next())
    night = scene.palette.background
    glow = Color(hue: night.hue + 12, saturation: 42, brightness: 46)
  }

  mutating func draw() -> Strip {
    var strip = Strip(night)
    drawAir(on: &strip)
    drawStars(on: &strip)
    if scene.hasRing { drawRing(on: &strip) } else { drawMoons(on: &strip) }
    if scene.planets.count > 1 { drawClouds(on: &strip) }
    let lie = Ground.Lie(lift: random.uniform(-5, 5), stretch: random.uniform(0.85, 1.2))
    if let kind = Ground.Kind(scene) {
      Ground(kind: kind, scene: scene, noise: noise, glow: glow, lie: lie).draw(on: &strip)
    } else {
      Sea(scene: scene, noise: noise, glow: glow, moon: moon).draw(on: &strip)
    }
    return strip
  }

  /// From the night above to the glow at the horizon, in seven steps.
  private func drawAir(on strip: inout Strip) {
    let ramp = (0..<7).map { step in
      let way = Double(step) / 6
      return night.mixed(with: glow, way * way.squareRoot().squareRoot())
    }
    for y in 0..<Strip.height {
      let way = (Double(y) - 60) / (Self.horizon + 6 - 60)
      for x in 0..<Strip.width { strip[x, y] = ramp[stepped(way, ramp.count, x, y)] }
    }
  }

  /// At random, never closer than 25 pixels as in the planet's picture, and fewer towards the horizon.
  private mutating func drawStars(on strip: inout Strip) {
    let (bright, faint) = (scene.palette.star[0], scene.palette.star[1])
    let end = Self.horizon - 12
    var places: [(x: Double, y: Double)] = []
    for _ in 0..<400 {
      let place = (x: random.next() * Double(Strip.width), y: random.next() * end)
      guard places.allSatisfy({ distance($0.x - place.x, $0.y - place.y) >= 25 }) else { continue }
      places.append(place)
      let color = random.choice([bright, faint, nil], weights: [3, 6, 2])
      guard random.next() > (place.y / end - 0.55) * 2.2, let color else { continue }
      // Where the time and the battery stand only faint ones.
      strip[Int(place.x), Int(place.y)] = place.y < 90 ? faint : color
    }
  }

  /// From the ground a ring is an arch from horizon to horizon.
  private mutating func drawRing(on strip: inout Strip) {
    let middle = random.uniform(0.35, 0.65) * Double(Strip.width)
    let colors = scene.palette.satellite
    for x in 0..<Strip.width {
      let way = (Double(x) - middle) / 250
      guard abs(way) < 1 else { continue }
      let top = 118 + (1 - (1 - way * way).squareRoot()) * 92
      // With two gaps in it.
      for deep in 0..<15 where ![5, 10, 11].contains(deep) {
        let y = Int(top.rounded(.up)) + deep
        guard y < Strip.height else { break }
        let grain = noise.value(Double(x) * 0.09, Double(deep) * 0.9, 1.5)
        guard grain >= -0.5 else { continue }
        strip.blend(x, y, grain > 0.25 ? colors[0] : colors[1], deep < 5 ? 0.32 : deep < 10 ? 0.42 : 0.21)
      }
    }
  }

  /// The planet's three largest.
  private mutating func drawMoons(on strip: inout Strip) {
    let places = [(0.66, 121.0), (0.40, 113), (0.83, 137)]
    let moons = scene.satellites.sorted { $0.diameter > $1.diameter }
    for (index, (moon, place)) in zip(moons, places).enumerated() {
      let x = Int((place.0 + random.uniform(-0.06, 0.06)) * Double(Strip.width))
      let y = Int(place.1 + random.uniform(-6, 6))
      if index == 0 { self.moon = x }
      drawMoon(index == 0 ? moon.diameter * 3 + 6 : moon.diameter + 3, moon.color, at: (x, y), on: &strip)
    }
  }

  /// With its night side and a few craters.
  private mutating func drawMoon(_ diameter: Int, _ color: Color, at centre: (x: Int, y: Int), on strip: inout Strip) {
    let radius = Double(diameter) / 2
    let craters = (0..<max(1, diameter / 4)).map { _ in
      (
        x: random.uniform(-0.6, 0.6) * radius, y: random.uniform(-0.7, 0.7) * radius,
        radius: random.uniform(0.12, 0.26) * radius + 0.4
      )
    }
    let phase = random.uniform(0.25, 0.75) * radius
    let (dark, unlit) = (color.shaded(0.72), color.mixed(with: strip[centre.x, centre.y], 0.88))
    for (row, width) in PixelDisc(diameter: diameter).rows.enumerated() {
      for column in (diameter - width) / 2..<(diameter + width) / 2 {
        let (x, y) = (Double(column) + 0.5 - radius, Double(row) + 0.5 - radius)
        let away = distance(x - phase, y + phase * 0.35) / radius
        let isDark = away > 0.8 || craters.contains { distance(x - $0.x, y - $0.y) < $0.radius }
        strip[centre.x - diameter / 2 + column, centre.y - diameter / 2 + row] =
          away >= 0.98 ? unlit : isDark ? dark : color
      }
    }
  }

  private func drawClouds(on strip: inout Strip) {
    let cloud = scene.palette.cloud[0]
    for y in 100..<Strip.height {
      let least = 0.30 + abs((Double(y) - 100) / (Self.horizon - 100) - 0.75) * 0.5
      for x in 0..<Strip.width {
        let value = noise.value(Double(x) * 0.016, Double(y) * 0.11, 2.5, octaves: 3)
        if value > least { strip.blend(x, y, cloud, value > least + 0.14 ? 0.30 : 0.16) }
      }
    }
  }
}

/// How long the way is that goes `x` across and `y` down.
func distance(_ x: Double, _ y: Double) -> Double { (x * x + y * y).squareRoot() }
