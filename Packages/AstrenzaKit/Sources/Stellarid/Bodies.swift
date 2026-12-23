import Foundation

/// What covers a planet.
enum Surface: CaseIterable {
  case simplex
  case ridged
  case domainWarping
  case verticalStripes
  case horizontalStripes
  case gradation

  /// How much of the planet each of its three colours gets.
  var weights: [Double] {
    switch self {
    case .simplex, .domainWarping: [8, 6, 11]
    case .ridged: [2, 1, 1]
    case .verticalStripes: [2, 3, 2]
    case .horizontalStripes: [1, 2, 1]
    case .gradation: [2, 1, 2]
    }
  }
}

/// A disc of pixels.
struct PixelDisc {
  /// The width of each of its rows.
  let rows: [Int]

  init(diameter: Int) {
    var rows = Array(repeating: 0, count: diameter)
    let parity = 1 - diameter % 2
    let start = diameter / 2 - parity
    var x = 0
    var y = -start
    var error = 2 - 2 * start
    repeat {
      let last = error
      if last > y || error > x {
        rows[y + start] = x * 2 + 1 + parity
        rows[diameter - y - start - 1] = x * 2 + 1 + parity
        y += 1
        error += y * 2 + 1
      }
      if last <= x {
        x += 1
        error += x * 2 + 1
      }
    } while y <= 0
    self.rows = rows
  }
}

/// The planet, or the clouds around it: a ball with a surface of three colours, some of them holes.
struct Planet {
  let diameter: Int
  let surface: Surface
  let noise: Noise
  let weights: [Double]
  let colors: [Color?]
  /// The colour of the far side, seen through the holes; nil where there are none.
  let backColor: Color?

  func drawFront(on canvas: inout Canvas) {
    draw(on: &canvas, direction: 1, from: 0) { $0 }
  }

  func drawBack(on canvas: inout Canvas) {
    guard let backColor else { return }
    draw(on: &canvas, direction: -1, from: 1) { $0 == nil ? nil : backColor }
  }

  private func draw(on canvas: inout Canvas, direction: Double, from side: Double, _ shown: (Color?) -> Color?) {
    let top = Double(Canvas.height) / 2 - Double(diameter) / 2
    for (row, width) in PixelDisc(diameter: diameter).rows.enumerated() {
      for column in 0..<width {
        let along = ((Double(column) / Double(width) + side) * Double(diameter)).rounded(.down)
        canvas.set(
          direction * (Double(column) - Double(width) / 2 + 0.5) + Double(Canvas.width) / 2, Double(row) + top,
          shown(color(along, Double(row))))
      }
    }
  }

  /// The colour of a place on the surface, which is twice as wide as high: the near side and the far side.
  private func color(_ x: Double, _ y: Double) -> Color? {
    let height = Double(diameter)
    let width = height * 2
    let longitude = x / width * (Double.pi * 2)
    let latitude = y / height * Double.pi
    let point = (
      sin(latitude) * cos(longitude) + 1, sin(latitude) * sin(longitude) + 1, cos(latitude) + 1
    )
    func stripes(_ place: Double) -> Double {
      (cos((place + noise.simplex(point.0, point.1, point.2)) * height / 32 * (Double.pi * 2)) + 1) * 0.5
    }
    let value =
      switch surface {
      case .simplex: noise.simplex(point.0, point.1, point.2)
      case .ridged: noise.ridged(point.0, point.1, point.2)
      case .domainWarping: noise.domainWarping(point.0, point.1, point.2)
      case .verticalStripes: stripes(4 * x / width)
      case .horizontalStripes: stripes(4 * y / height)
      case .gradation: (y + noise.simplex(point.0, point.1, point.2) * 20) / (height + 20)
      }
    return colors[Alea.index(of: value, weights: weights)]
  }
}

/// A moon, or a stone of the ring.
struct Satellite {
  private let diameter: Int
  private let color: Color
  private let place: (x: Double, y: Double)
  /// Before the planet, not behind it.
  let isInFront: Bool

  init(size: Double, inRing: Bool, colors: [Color], _ random: inout Alea) {
    diameter = Int(random.integer(2, size / 8))
    color = random.choice(colors, weights: [1, 1])
    let speed = random.uniform(0.5, 1.5)
    let long = random.integer(size * 3 / 4, size)
    let short = random.integer(size / 8, size / 4)
    let start = random.integer(0, 360)
    let tilt = inRing ? 0 : random.integer(-90, 90) * Double.pi / 180
    let angle = (-start * speed).truncatingRemainder(dividingBy: 360) * Double.pi / 180
    let orbit = (long * cos(angle), short * sin(angle))
    place = (
      orbit.0 * cos(tilt) - orbit.1 * sin(tilt), orbit.0 * sin(tilt) + orbit.1 * cos(tilt)
    )
    isInFront = abs(angle) >= Double.pi
  }

  func draw(on canvas: inout Canvas) {
    for (row, width) in PixelDisc(diameter: diameter).rows.enumerated() {
      for column in 0..<width {
        canvas.set(
          place.x + Double(column) + Double(Canvas.width) / 2 - Double(width) / 2 + 0.5,
          place.y + Double(row) + Double(Canvas.height) / 2 - Double(diameter) / 2, color)
      }
    }
  }
}

/// Where the stars stand: spread at random and never closer than 25 pixels, as poisson-disk-sampling does it.
enum StarPlaces {
  private static let distance = 25.0

  static func filled(width: Double, height: Double, _ random: inout Alea) -> [(x: Double, y: Double)] {
    let first = random.next() * width
    var places = [(x: first, y: random.next() * height)]
    var next = 0
    let least = distance + 1e-14
    while next < places.count {
      let from = places[next]
      var tries = 0
      while tries < 20 {
        tries += 1
        let away = least + (2 * distance - least) * random.next()
        let angle = random.next() * Double.pi * 2
        let place = (x: from.x + cos(angle) * away, y: from.y + sin(angle) * away)
        guard 0..<width ~= place.x, 0..<height ~= place.y,
          places.allSatisfy({ square($0.x - place.x) + square($0.y - place.y) >= distance * distance })
        else { continue }
        places.append(place)
        // A star that got a neighbour is tried again from the start.
        tries = 0
      }
      next += 1
    }
    return places
  }

  private static func square(_ number: Double) -> Double { number * number }
}
