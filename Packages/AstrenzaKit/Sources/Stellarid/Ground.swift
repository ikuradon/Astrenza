/// The land of every planet but one like the earth (`Sea`): five layers, one before the other, the farthest in haze.
struct Ground {
  /// What covers the planet makes the ground.
  enum Kind {
    case hills
    case peaks
    case mesas
    case columns
    /// Of a planet of gas there is nothing to stand on.
    case clouds
    case dunes
    /// Of a hollow planet, with holes.
    case shell

    /// `nil`: the sea.
    init?(_ scene: Scene) {
      switch (scene.mode, scene.planets[0].surface) {
      case (.earth, _): return nil
      case (.cavity, _): self = .shell
      case (_, .simplex): self = .hills
      case (_, .ridged): self = .peaks
      case (_, .domainWarping): self = .mesas
      case (_, .verticalStripes): self = .columns
      case (_, .horizontalStripes): self = .clouds
      case (_, .gradation): self = .dunes
      }
    }
  }

  /// How much higher this ground stands than others of its kind, and how wide it is drawn.
  struct Lie {
    let lift: Double
    let stretch: Double
  }

  let kind: Kind
  let scene: Scene
  let noise: Noise
  let glow: Color
  let lie: Lie
  /// The planet's, without its holes.
  let colors: [Color]

  init(kind: Kind, scene: Scene, noise: Noise, glow: Color, lie: Lie) {
    (self.kind, self.scene, self.noise, self.glow, self.lie) = (kind, scene, noise, glow, lie)
    colors = scene.palette.planet.compactMap(\.self)
  }

  func draw(on strip: inout Strip) {
    let layers = (0..<Layer.count).map(layer)
    for layer in layers {
      for x in 0..<Strip.width {
        // What stands before it hides the rest.
        let end = layers[(layer.number + 1)...].map { $0.crest.firstRow(x) }.min() ?? Strip.height
        let first = layer.crest.firstRow(x)
        if first < end { drawColumn(x, first..<end, of: layer, on: &strip) }
      }
      if kind == .shell { drawHoles(in: layer, on: &strip) }
    }
  }

  private func drawColumn(_ x: Int, _ rows: Range<Int>, of layer: Layer, on strip: inout Strip) {
    let start = Double(Strip.height) - layer.crest[x]
    let foot = noise.line(Double(x) * 0.018, layer.lane + 9, octaves: 2) * 5 - 4
    let wave = wave(x, layer)
    for y in rows {
      let place = Place(x: x, y: y, deep: Double(y) - start, wave: wave)
      let light = light(at: place, layer)
      let color = isSnow(light, layer) ? scene.palette.cloud[0] : color(at: place, layer)
      // Haze lies at the feet of a layer, before the next one.
      let haze = layer.isNearest ? 0 : Double(stepped((place.deep + foot) / 34, 4, x, y, soft: 0.3)) * 0.09
      strip[x, y] = color.shaded(layer.light * light).mixed(with: layer.mist, layer.haze + haze)
    }
  }
}

/// One of the ground's layers.
struct Layer {
  static let count = 5

  /// 0 is the farthest.
  let number: Int
  /// 0 is the farthest, 1 the nearest.
  let near: Double
  /// Its own place in the noise.
  let lane: Double
  /// How fine its shapes are, for a pixel.
  let grain: Double
  let color: Color
  let light: Double
  let haze: Double
  let mist: Color
  let crest: Crest

  var isNearest: Bool { number == Self.count - 1 }
}

/// How high a layer stands over the lower edge in each column, and in a few beside the picture.
struct Crest {
  private static let beside = 8
  private let heights: [Double]

  init(_ height: (Double) -> Double) {
    heights = (-Self.beside..<Strip.width + Self.beside).map { height(Double($0)) }
  }

  subscript(_ x: Int) -> Double { heights[min(max(x + Self.beside, 0), heights.count - 1)] }

  func firstRow(_ x: Int) -> Int { min(max(Int((Double(Strip.height) - self[x]).rounded()), 0), Strip.height) }

  /// How far it falls from `reach` columns before `x` to as many behind it. Above 0 it looks to the light.
  func fall(_ x: Int, _ reach: Int) -> Double { self[x - reach] - self[x + reach] }
}

extension Ground {
  private func layer(_ number: Int) -> Layer {
    let near = Double(number) / Double(Layer.count - 1)
    let lane = Double(number) * 3.1 + 0.7
    let grain = [0.013, 0.012, 0.0095, 0.0075, 0.006][number] * lie.stretch
    let base = [58.0, 47, 36, 24, 9][number] + lie.lift * (1 - Double(number) * 0.2)
    let heights: [Double] =
      switch kind {
      case .hills, .shell: [16, 17, 17, 15, 12]
      case .peaks: [26, 27, 26, 17, 11]
      case .mesas: [18, 25, 22, 15, 10]
      case .columns: [24, 30, 28, 20, 12]
      case .clouds: [9, 10, 11, 12, 12]
      case .dunes: [9, 11, 13, 14, 13]
      }
    let order =
      switch kind {
      case .dunes: [0, 0, 1, 1, 2]
      case .peaks: [0, 0, 1, 2, 2]
      default: [0, 1, 0, 1, 2]
      }
    let color = colors[order[number] % colors.count]
    return Layer(
      number: number, near: near, lane: lane, grain: grain, color: color,
      light: [0.80, 0.72, 0.62, 0.50, 0.36][number], haze: [0.62, 0.42, 0.24, 0.10, 0][number],
      mist: glow.mixed(with: color.shaded(0.6), 0.3),
      crest: Crest { x in
        let height = base + shape(x, near: near, lane: lane, grain: grain, height: heights[number])
        // The flat tops of columns lie on whole pixels.
        return kind == .columns ? height.rounded() : height
      })
  }

  /// How far the ground stands over its base.
  private func shape(_ x: Double, near: Double, lane: Double, grain: Double, height: Double) -> Double {
    let place = x * grain + lane * 13.7
    switch kind {
    case .hills, .shell:
      return height * noise.line(place, lane, octaves: 3)
    case .peaks:
      let ridge = max(0, (noise.ridge(place * 1.1, lane, octaves: near > 0.6 ? 3 : 4) - 0.35) / 0.65)
      return height * (1.75 * ridge * ridge.squareRoot() - 0.45)
    case .mesas:
      let steps = (noise.line(place * 1.15, lane, octaves: 2) * 0.5 + 0.5) * 3
      let step = steps.rounded(.down)
      let rough = noise.line(place * 9, lane + 5, octaves: 2) * 0.9
      return height * (1.9 * (step + min(1, (steps - step) * 5)) / 3 - 0.6) + rough
    case .columns:
      let wide = (5 + near * 6.5).rounded()
      let column = (x / wide).rounded(.down)
      let own = noise.value(column * 3.7, lane * 5, 9.5)
      let group = noise.line(column * wide * grain * 1.3 + lane * 13.7, lane, octaves: 2)
      return height * (group * 0.95 + own * 0.32) - 2
    case .clouds:
      return cloudTop(x, gap: 13 + near * 14, lane) * 0.55 - 4 + height * noise.line(place * 0.8, lane, octaves: 2)
    case .dunes:
      let waves = x * grain * 0.62 + noise.line(place * 0.5, lane, octaves: 1) * 0.55 + lane * 3.3
      let wave = waves.rounded(.down)
      let high = 0.75 + 0.45 * noise.value(wave * 2.9, lane * 5, 6.5)
      // Slowly up, and down the steep side.
      let way = waves - wave
      let part = way < 0.68 ? way / 0.68 : (1 - way) / 0.32
      let root = part.squareRoot()
      let form = part * root.squareRoot() * (way < 0.68 ? root : 1)
      return height * high * form - 3 + noise.line(place * 0.6, lane + 2, octaves: 1) * 3
    }
  }

  /// The highest of the balls that stand around here.
  private func cloudTop(_ x: Double, gap: Double, _ lane: Double) -> Double {
    let here = (x / gap).rounded(.down)
    return [here - 1, here, here + 1].map { ball in
      let radius = gap * (0.62 + 0.42 * noise.value(ball * 2.3, lane * 7, 4.5))
      let away = x - (ball + 0.5 + 0.35 * noise.value(ball * 1.7, lane * 3, 8.5)) * gap
      return max(0, radius * radius - away * away).squareRoot()
    }.max() ?? 0
  }
}
