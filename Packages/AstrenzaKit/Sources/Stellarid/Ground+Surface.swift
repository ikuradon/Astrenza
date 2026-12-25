/// How the layers of a ground look: which of the planet's colours they show where, and how the light falls on them.
extension Ground {
  /// A pixel of a layer.
  struct Place {
    let x: Int
    let y: Int
    /// How far under the layer's upper edge.
    let deep: Double
    /// `wave(_:_:)` of its column.
    let wave: Double

    var isEdge: Bool { deep < 1 }
  }

  /// What lines in the ground follow, -1 to 1.
  func wave(_ x: Int, _ layer: Layer) -> Double {
    switch kind {
    case .peaks: noise.value(Double(x) * 0.12, 0, layer.lane)
    case .mesas, .clouds: noise.line(Double(x) * 0.02, layer.lane, octaves: 2)
    case .hills, .shell, .columns, .dunes: 0
    }
  }

  func color(at place: Place, _ layer: Layer) -> Color {
    switch kind {
    case .mesas:
      // Layers of stone.
      switch Int(((Double(Strip.height - place.y) + place.wave * 3) / 4).rounded(.down)) % 5 {
      case 2: return colors[2]
      case 4: return colors[0]
      default: return layer.color
      }
    case .clouds:
      return Int(((place.deep + place.wave * 5) / 7).rounded(.down)) % 2 == 1 ? colors[1] : layer.color
    case .hills, .shell:
      let (x, y) = (Double(place.x) * layer.grain * 4, Double(place.y) * layer.grain * 12)
      guard noise.value(x, y, layer.lane, octaves: 3) > 0.25 else { return layer.color }
      return colors[2 % colors.count].mixed(with: layer.color, 0.45)
    case .peaks, .columns, .dunes:
      return layer.color
    }
  }

  /// A planet with clouds has snow on its far peaks, where the light falls on them.
  func isSnow(_ light: Double, _ layer: Layer) -> Bool {
    kind == .peaks && light > 1.4 && scene.planets.count > 1 && layer.number < 3
  }

  /// 1 is the layer's own colour.
  func light(at place: Place, _ layer: Layer) -> Double {
    switch kind {
    case .peaks: lightOnPeaks(place, layer)
    case .dunes: lightOnDunes(place, layer.crest)
    case .mesas: lightOnMesas(place, layer.crest)
    case .columns: lightOnColumns(place, layer.crest)
    case .clouds: lightOnClouds(place, layer.crest)
    case .hills, .shell: lightOnHills(place, layer)
    }
  }

  private func lightOnPeaks(_ place: Place, _ layer: Layer) -> Double {
    // The edge between light and shadow is no straight line.
    let bend = noise.value(Double(place.x) * 0.022, Double(place.y) * 0.026, layer.lane, octaves: 3)
    let fall = layer.crest.fall(place.x + Int((bend * (2 + place.deep * 0.36)).rounded()), 4)
    guard fall > 0.4 else { return 0.72 }
    return place.deep < 6 + 4 * place.wave ? 1.42 : 1.16
  }

  private func lightOnDunes(_ place: Place, _ crest: Crest) -> Double {
    let fall = crest.fall(place.x - Int((place.deep * 0.9).rounded()), 2)
    if place.isEdge { return fall > 0 ? 1.2 : 1.35 }
    return fall > 0.35 && place.deep < 26 ? 0.72 : place.deep < 8 ? 1.12 : 1
  }

  private func lightOnMesas(_ place: Place, _ crest: Crest) -> Double {
    if place.deep < 1.5 { return 1.38 }
    let fall = crest.fall(place.x, 3)
    return fall > 2 ? 1.2 : fall < -2 ? 0.7 : place.deep < 8 ? 1.02 : 0.9
  }

  private func lightOnColumns(_ place: Place, _ crest: Crest) -> Double {
    if place.isEdge { return 1.42 }
    // Their right side, and the gap at their left.
    if crest[place.x + 1] < crest[place.x] - 1 { return 1.25 }
    if crest[place.x - 1] != crest[place.x] { return 0.66 }
    return place.deep < 3 ? 1.12 : 0.94
  }

  private func lightOnClouds(_ place: Place, _ crest: Crest) -> Double {
    let fall = crest.fall(place.x, 2)
    if place.deep < 2 { return fall > -1.5 ? 1.38 : 1.12 }
    if place.deep < 6, fall > -0.5 { return 1.16 }
    return place.deep < 14 ? 1 : 0.88
  }

  private func lightOnHills(_ place: Place, _ layer: Layer) -> Double {
    if place.isEdge { return 1.35 }
    let bend = noise.value(Double(place.x) * 0.04, Double(place.y) * 0.07, layer.lane, octaves: 2)
    let shift = place.deep * 0.55 + bend * (1 + place.deep * 0.3)
    let fall = layer.crest.fall(place.x - Int(shift.rounded()), 5)
    return fall > 0.8 ? (place.deep < 9 ? 1.18 : 1.06) : fall < -1.2 ? 0.76 : 0.94
  }

  /// Through the holes of a hollow planet one sees the inside of its far side.
  func drawHoles(in layer: Layer, on strip: inout Strip) {
    let inside = scene.palette.cloud[1].shaded(0.16)
    let count = 7.0
    for hole in stride(from: 0, to: count, by: 1) {
      let middle = (hole + 0.5 + 0.4 * noise.value(hole * 5.3, layer.lane, 1.1)) / count * Double(Strip.width)
      let wide = (5 + layer.near * 9) * (1 + 0.45 * noise.value(hole * 3.1, layer.lane, 6.1))
      let high = wide * 0.36
      let row =
        Double(Strip.height) - layer.crest[Int(middle)] + high + 4 + 3 * noise.value(hole * 2.3, layer.lane, 2.1)
      for y in Int(row - high - 2)...Int(row + high + 2) {
        for x in Int(middle - wide - 2)...Int(middle + wide + 2) where Strip.holds(x, y) {
          guard Double(y) > Double(Strip.height) - layer.crest[x] + 1 else { continue }
          let away = distance((Double(x) + 0.5 - middle) / wide, (Double(y) + 0.5 - row) / high)
          if away < 0.86 {
            let isWall = Double(y) < row - high * 0.15 && away > 0.5
            strip[x, y] = isWall ? layer.color.shaded(layer.light * 0.4) : inside
          } else if away < 1.1 {
            let rim = layer.color.shaded(layer.light * (Double(y) > row ? 1.35 : 0.8))
            strip[x, y] = rim.mixed(with: layer.mist, layer.haze)
          }
        }
      }
    }
  }
}
