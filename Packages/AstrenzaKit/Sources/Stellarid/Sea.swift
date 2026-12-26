/// The ground of a planet like the earth: the sea with islands behind it, and the coast one stands on.
struct Sea {
  let scene: Scene
  let noise: Noise
  let glow: Color
  /// The column of the moon that shines on the water.
  let moon: Int?

  private static let start = Int(Landscape.horizon)

  func draw(on strip: inout Strip) {
    guard let water = scene.palette.planet[0], let wave = scene.palette.planet[1], let land = scene.palette.planet[2]
    else { return }
    drawIslands(land, on: &strip)
    drawWater(water, wave, on: &strip)
    drawCoast(land, on: &strip)
  }

  private func drawIslands(_ land: Color, on strip: inout Strip) {
    for (index, haze) in [0.60, 0.38].enumerated() {
      let lane = Double(index) * 4.3 + 1.1
      let foot = Self.start + index * 2
      for x in 0..<Strip.width {
        let place = Double(x) * 0.012 + lane * 9
        let high = noise.line(place, lane, octaves: 4) * Double(22 + index * 6) - Double(4 + index)
        guard high > 0 else { continue }
        for y in foot - Int(high)...foot {
          strip[x, y] = land.shaded(y == foot - Int(high) ? 0.68 : 0.52).mixed(with: glow, haze)
        }
      }
    }
  }

  private func drawWater(_ water: Color, _ wave: Color, on strip: inout Strip) {
    for y in Self.start..<Strip.height {
      // 0 at the horizon, 1 at the lower edge.
      let near = Double(y - Self.start) / Double(Strip.height - Self.start)
      let light = 0.62 - near * 0.26
      let (still, crest) = (water.shaded(light), wave.shaded(light * 1.16).mixed(with: glow, 0.45 * (1 - near)))
      for x in 0..<Strip.width {
        // Waves are short lines, longer and farther apart towards the front.
        let isWave = noise.value(Double(x) * (0.10 - near * 0.06), Double(y) * (1.25 - near * 0.75), 3.3) > 0.58
        let shine = Double(stepped((1 - near) * 0.75, 7, x, y, soft: 0.3)) / 8
        var color = isWave ? crest : still.mixed(with: glow, shine)
        // What the moon leaves on the water.
        let away = moon.map { abs(Double(x - $0)) / (5 + near * 34) } ?? 1
        if away < 1, noise.value(Double(x) * 0.09, Double(y) * 1.3, 8.1) > away * 0.9 - 0.15 {
          color = color.mixed(with: scene.palette.satellite[0], 0.42 * (1 - near * 0.6))
        }
        strip[x, y] = color
      }
    }
  }

  private func drawCoast(_ land: Color, on strip: inout Strip) {
    for x in 0..<Strip.width {
      // Higher on the left, where the avatar stands.
      let way = Double(x) / Double(Strip.width)
      let lean = 1 - 2 * way * way * (3 - 2 * way)
      let high = noise.line(Double(x) * 0.0085 + 31, 5.5, octaves: 3) * 26 + 6 + 8 * lean
      guard high > 0 else { continue }
      let start = Strip.height - Int(high)
      for y in start..<Strip.height {
        let light = y == start ? 0.59 : y < start + 4 ? 0.47 : 0.38
        let isSand = noise.value(Double(x) * 0.05, Double(y) * 0.12, 2.2, octaves: 3) > 0.25
        strip[x, y] = land.shaded(light * (isSand ? 1.15 : 1))
      }
    }
  }
}
