import Foundation

/// The colours of the rainy window.
enum RainInk {
  static let colors: [UInt32] = [
    0x0B0C1B, 0x13152B, 0x1C2040, 0x293057, 0x3B4675, 0x5A689E, 0x8D9DCA, 0xCFDBF2, 0x3D2540, 0x7D4348, 0xD2834B,
    0xFFCE86, 0x7A3058, 0xE35D70, 0x2D7A86, 0xFFF4DC,
  ]
  /// The next one up and down of each.
  static let lighter: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 15, 9, 10, 11, 15, 13, 11, 6, 15]
  static let darker: [UInt8] = [0, 0, 1, 2, 3, 4, 5, 6, 1, 8, 9, 10, 8, 12, 3, 11]

  static let amber: [UInt8] = [8, 9, 10, 11, 15]
  static let rose: [UInt8] = [8, 12, 13, 11, 15]
  static let teal: [UInt8] = [3, 14, 6, 7, 15]

  static func light(_ color: UInt8) -> UInt8 { lighter[Int(color)] }
  static func dark(_ color: UInt8) -> UInt8 { darker[Int(color)] }
  /// What water on the glass makes of it.
  static func lift(_ color: UInt8) -> UInt8 { color < 5 ? light(light(color)) : light(color) }
}

/// The town behind the window, out of focus, and what shines there.
struct RainTown {
  /// The first row of the glass, the last one, and where the street begins.
  static let top = 19
  static let low = 172
  static let road = 141

  /// A window or a small lamp, which goes out and on.
  struct Lamp {
    let x: Double
    let y: Double
    let radius: Double
    let ramp: [UInt8]
    let light: Int
    /// For how many frames it is as it is.
    let stays: Int
    let number: Int
  }

  /// A large light, near the street.
  struct StreetLamp {
    let x: Double
    let y: Double
    let radius: Double
    /// Nil: a traffic light.
    let ramp: [UInt8]?
    var light = 1

    func isNear(_ x: Double, _ y: Double, within reach: Double) -> Bool {
      (self.x - x) * (self.x - x) + (self.y - y) * (self.y - y) < reach * reach
    }
  }

  static let street = [
    StreetLamp(x: 14, y: 121, radius: 6.4, ramp: RainInk.amber, light: 2),
    StreetLamp(x: 82, y: 116, radius: 7.4, ramp: RainInk.amber),
    StreetLamp(x: 62, y: 130, radius: 5.2, ramp: RainInk.rose),
    StreetLamp(x: 33, y: 132, radius: 4.4, ramp: RainInk.amber),
    StreetLamp(x: 95, y: 134, radius: 5.4, ramp: RainInk.rose),
    StreetLamp(x: 48, y: 116, radius: 4.4, ramp: nil),
  ]

  let picture: ChillCells
  let lamps: [Lamp]

  init() {
    var light = [Double](repeating: 0, count: ChillCells.count)
    // The town lights the sky from below, so that its houses stand out.
    for y in 0..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        let cloud = ChillGrain.clouds(Double(x) * 0.03, Double(y) * 0.06, 3) - 0.5
        light[ChillCells.index(x, y)] = 0.24 + 0.72 * Double(y).part(19, 104) + cloud * 0.16
      }
    }
    lamps = Self.houses(in: &light)
    for y in Self.road..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        let puddle = ChillGrain.field(Double(x) * 0.05, Double(y) * 0.35, 5) - 0.5
        light[ChillCells.index(x, y)] = 0.36 - 0.2 * Double(y).part(Double(Self.road), Double(Self.low)) + puddle * 0.2
      }
    }
    for _ in 0..<2 { light = Self.blurred(light) }
    let picture = ChillCells()
    for y in 0..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        picture.set(x, y, ChillCells.step(light[ChillCells.index(x, y)], of: [0, 1, 2, 3, 4], x, y, edge: 0.16))
      }
    }
    self.picture = picture
  }

  /// Three rows of them, the nearest last and darkest. Returns their windows.
  private static func houses(in light: inout [Double]) -> [Lamp] {
    var lamps: [Lamp] = []
    for (row, base, tone, high) in [(1, 132, 0.47, 44.0), (2, 138, 0.27, 42), (3, 144, 0.06, 30)] {
      var (x, number) = (-6, 0)
      while x < ChillCells.columns {
        let width = 13 + Int(ChillGrain.hash(number, row, 1) * 11)
        let height = Int(high * (0.5 + ChillGrain.hash(number, row, 2) * 0.8))
        let wall = tone + ChillGrain.hash(number, row, 3) * 0.06
        for y in max(base - height, 0)..<min(base + 12, ChillCells.rows) {
          for column in max(x, 0)..<max(min(x + width, ChillCells.columns), 0) {
            light[ChillCells.index(column, y)] = wall
          }
        }
        for y in stride(from: base - height + 5, to: base - 6, by: 7) where row > 1 {
          for column in stride(from: x + 4, to: x + width - 2, by: 6) {
            if let lamp = window(column, y, row, lamps) { lamps.append(lamp) }
          }
        }
        x += width + (ChillGrain.hash(number, row, 4) > 0.5 ? 4 : 0)
        number += 1
      }
    }
    return lamps
  }

  private static func window(_ x: Int, _ y: Int, _ row: Int, _ others: [Lamp]) -> Lamp? {
    let (across, down) = (Double(x), Double(y))
    guard ChillGrain.hash(x, y, row) > 0.58,
      !street.contains(where: { $0.isNear(across, down, within: $0.radius + 4) }),
      !others.contains(where: { pow($0.x - across, 2) + pow($0.y - down, 2) < 26 })
    else { return nil }
    let isNear = row > 2
    return Lamp(
      x: across + (isNear ? 0 : 0.5), y: down + (isNear ? 0 : 0.5), radius: isNear ? 2.4 : 1.7,
      ramp: ChillGrain.hash(x, y, 9) > 0.88 ? RainInk.teal : RainInk.amber,
      light: isNear || ChillGrain.hash(x, y, 5) > 0.7 ? 2 : 1, stays: 90 + Int(ChillGrain.hash(x, y, 8) * 260),
      number: others.count)
  }

  private static func blurred(_ light: [Double]) -> [Double] {
    var blurred = light
    for y in 0..<ChillCells.rows {
      for x in 0..<ChillCells.columns {
        var (sum, count) = (0.0, 0.0)
        for row in max(y - 1, 0)...min(y + 1, ChillCells.rows - 1) {
          for column in max(x - 1, 0)...min(x + 1, ChillCells.columns - 1) {
            sum += light[ChillCells.index(column, row)]
            count += 1
          }
        }
        blurred[ChillCells.index(x, y)] = sum / count
      }
    }
    return blurred
  }
}

/// How a light looks through wet glass.
extension ChillCells {
  /// A disc that adds to what shines there already; a large one has a rim and a glow about it.
  func shine(_ x: Double, _ y: Double, _ radius: Double, _ ramp: [UInt8], _ light: Int) {
    if radius > 4 {
      oval(x, y, radius + 3.4, radius + 3.4) { spot in
        see(spot.x, spot.y) < 5 && spot.dither + 0.5 < (1 - spot.out) * 1.5 ? ramp[light > 1 ? 1 : 0] : nil
      }
    }
    let rim = radius > 3 ? pow(1 - 1.3 / radius, 2) : 2
    oval(x, y, radius, radius) { spot in
      let was = ramp.firstIndex(of: see(spot.x, spot.y)).map { $0 + 1 } ?? 0
      return ramp[min(max(light + (spot.out > rim ? 1 : 0), was, 0), 4)]
    }
  }

  /// Its light on the street: strokes that lie, wide and near, and never still.
  func lie(_ x: Double, _ radius: Double, _ ramp: [UInt8], _ light: Int, _ frame: Int) {
    let sheet = Self.cell(radius * 9)
    for y in (RainTown.road + 4)..<RainTown.low {
      let near = Double(y - RainTown.road) / Double(RainTown.low - RainTown.road)
      let passes = ChillGrain.field(Double(y) * 1.7, Double(frame) * 0.1, sheet)
      if passes < 0.3 + near * 0.22 { continue }
      let wide = radius * (passes - 0.12) * 1.25
      let off = (ChillGrain.field(Double(y) * 1.3, Double(frame) * 0.08, 4) - 0.5) * 6 * near
      for step in stride(from: Self.cell(-wide), through: Int(floor(wide)), by: 1) {
        let less = (Double(abs(step)) > wide * 0.55 ? 1 : 0) + (near > 0.5 ? 1 : 0)
        put(x + Double(step) + off, Double(y), ramp[min(max(light - less, 0), 4)])
      }
    }
  }
}
