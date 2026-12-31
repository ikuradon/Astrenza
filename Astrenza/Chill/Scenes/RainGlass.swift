import Foundation

/// The pane between the room and the town: wet, with drops on it, and misted over while somebody draws there.
struct RainGlass {
  let town: ChillCells
  /// What is behind the pane now.
  let behind: ChillCells
  let mist: Double
  /// The colours of the large lights now.
  let shining: [UInt8]

  /// How far out a place is in the part that mists over, squared.
  private static func out(_ x: Double, _ y: Double) -> Double {
    let (across, down) = ((x - 49) / 47, (y - 73) / 43)
    return across * across + down * down
  }

  /// Mists the pane over, but for `drawing`.
  static func breathe(on cells: ChillCells, _ mist: Double, _ drawing: Set<Int>) {
    for y in RainTown.top..<128 {
      for x in 4..<(ChillCells.columns - 4) {
        let cloud = ChillGrain.clouds(Double(x) * 0.1, Double(y) * 0.1, 8) - 0.5
        let thick = mist * 1.5 - out(Double(x), Double(y)) * 1.05 + cloud * 0.5
        guard thick > 0.1 else { continue }
        let index = ChillCells.index(x, y)
        let color = cells.cells[index]
        if drawing.contains(index) {
          if color < 5 { cells.cells[index] = thick > 0.5 ? (color > 1 ? 1 : 0) : min(color, 2) }
        } else if color < 5 {
          let up: UInt8 = thick > 0.35 ? 2 : 1
          cells.cells[index] = min(max(color + up, up + 2), 5)
        } else {
          cells.cells[index] = RainInk.light(color)
        }
      }
    }
  }

  private static func place(_ x: Double, _ y: Double) -> Int {
    ChillCells.index(
      min(max(ChillCells.cell(x), 4), ChillCells.columns - 5),
      min(max(ChillCells.cell(y), RainTown.top), RainTown.low))
  }

  /// `wet`: for how many frames a cell stays wet, 90 being just now.
  func drawTrails(on cells: ChillCells, _ wet: (Int) -> Int) {
    for y in RainTown.top..<RainTown.low {
      for x in 4..<(ChillCells.columns - 4) {
        let index = ChillCells.index(x, y)
        let left = wet(index)
        if left > 0 {
          if ChillGrain.hash(x, y >> 1, 4) < Double(left) / 60 {
            cells.cells[index] = RainInk.lift(behind.cells[index])
          }
        } else if y < 104, cells.cells[index] < 5, ChillGrain.hash(x, y, 21) > 0.982 {
          cells.cells[index] = RainInk.light(cells.cells[index])
        }
      }
    }
  }

  func draw(_ drop: RainScene.Drop, on cells: ChillCells) {
    let (x, y, radius) = (drop.x, drop.y, drop.radius)
    let isMisted = mist > 0 && Self.out(x, y) < mist
    if isMisted, radius < 1.7 { return }
    let lamp = RainTown.street.firstIndex { $0.isNear(x, y, within: $0.radius - 0.6) }
    if y > 112, radius < 1.15, drop.speed == 0 { return }
    if radius < 0.85 {
      // Small ones over the lights are only speckle.
      if lamp != nil { return }
      let color = RainInk.lift(behind.cells[Self.place(x, y)])
      cells.put(x, y, color)
      if radius > 0.68 { cells.put(x, y + 1, color < 7 ? RainInk.light(color) : color) }
      return
    }
    let high = radius * 1.2 + min(drop.speed, 2.4) * 0.5
    let color = color(of: drop, before: lamp, isMisted: isMisted)
    let low = lamp.map { RainInk.light(shining[$0]) } ?? RainInk.light(RainInk.light(color))
    for step in stride(from: -Int(ceil(high)), through: Int(floor(high)), by: 1) {
      let down = Double(step)
      let half = radius * sqrt(max(1 - pow(down / high, 2), 0)) * (drop.speed > 0 && down < 0 ? 0.75 : 1)
      let shade = isMisted || down < -high * 0.5 ? color : down <= high * 0.3 ? RainInk.light(color) : low
      let wide = ChillCells.cell(half)
      for column in -wide...wide { cells.put(x + Double(column), y + down, shade) }
    }
    if !isMisted, lamp == nil, radius > 1.15, let light = nearest(x, y) {
      cells.put(x + radius * 0.3, y + high * 0.6, light)
      if radius > 1.9 { cells.put(x + radius * 0.3 - 1, y + high * 0.6, light) }
    }
    let gleam: UInt8 = isMisted ? 6 : lamp != nil ? 15 : radius > 1.3 || y < 90 ? 7 : 6
    cells.put(x - radius * 0.35, y - high * 0.2, gleam)
  }

  /// One colour for the whole drop: a small picture of the town in each of them is only speckle.
  private func color(of drop: RainScene.Drop, before lamp: Int?, isMisted: Bool) -> UInt8 {
    let place = Self.place(drop.x, drop.y)
    if isMisted { return behind.cells[place] }
    return lamp.map { RainInk.dark(shining[$0]) } ?? RainInk.light(town.cells[place])
  }

  /// The colour of the lamp that shines in a drop there.
  private func nearest(_ x: Double, _ y: Double) -> UInt8? {
    let far = RainTown.street.map { pow($0.x - x, 2) + pow($0.y - y, 2) }
    guard let best = far.indices.min(by: { far[$0] < far[$1] }), far[best] < 900 else { return nil }
    return shining[best]
  }
}

/// The surprise of the rainy window: it mists over, and somebody draws on it with a finger.
struct FingerDrawing: Sendable {
  struct Point: Sendable {
    let x: Double
    let y: Double

    init(_ x: Double, _ y: Double) { (self.x, self.y) = (x, y) }
  }

  /// In the order the finger goes.
  let points: [Point]

  /// A planet, a cat and a face.
  static let all = [planet, cat, face]

  /// What is drawn when the pane has been misting over for `frame` frames, as places in the picture.
  func cells(at frame: Int) -> Set<Int> {
    let drawn = Double(frame - 18) * 2.1
    var cells: Set<Int> = []
    func add(_ x: Int, _ y: Int) { cells.insert(ChillCells.index(x, y)) }
    for (number, point) in points.enumerated() where Double(number) < drawn {
      let (x, y) = (ChillCells.cell(point.x), ChillCells.cell(point.y))
      for (across, down) in [(0, 0), (1, 0), (0, 1), (1, 1)] { add(x + across, y + down) }
    }
    // Here and there a drop runs down from it.
    for number in 0..<9 where drawn > 100 && 4 + number * 10 < points.count {
      let point = points[4 + number * 10]
      guard point.y > 68 else { continue }
      let long = min(Double(frame - 66 - number * 4) * 0.4, 6 + ChillGrain.hash(number, 5) * 16)
      for step in stride(from: 0, to: long, by: 1) {
        add(ChillCells.cell(point.x), ChillCells.cell(point.y) + 1 + Int(step))
      }
    }
    return cells
  }

  // MARK: - What it draws

  private static func arc(
    _ x: Double, _ y: Double, _ radius: Double, _ angles: ClosedRange<Double>, _ steps: Int
  ) -> [Point] {
    (0...steps).map { step in
      let angle = (Double(step) / Double(steps)).mix(angles.lowerBound, angles.upperBound)
      return Point(x + cos(angle) * radius, y + sin(angle) * radius)
    }
  }

  private static func line(_ points: Point...) -> [Point] {
    zip(points, points.dropFirst()).flatMap { start, end in
      let steps = Int(ceil(hypot(end.x - start.x, end.y - start.y) / 1.4))
      return (0...steps).map { step in
        let part = Double(step) / Double(steps)
        return Point(part.mix(start.x, end.x), part.mix(start.y, end.y))
      }
    }
  }

  private static let planet: FingerDrawing = {
    let ring = (0...52).map { step in
      let angle = Double(step) / 52 * 5 - 1.02
      let (x, y) = (cos(angle) * 23, sin(angle) * 6.2)
      return Point(48 + x * 0.95 + y * 0.3, 73 + y * 0.95 - x * 0.3)
    }
    let star = line(Point(79, 55), Point(79, 59)) + line(Point(77, 57), Point(81, 57))
    return FingerDrawing(points: arc(48, 72, 12, -1.9...4.7, 44) + ring + star)
  }()

  private static let cat: FingerDrawing = {
    let ears = line(
      Point(38, 69), Point(36, 56), Point(44, 64), Point(52, 64), Point(60, 56), Point(58, 69))
    let eyes = line(Point(43, 75), Point(43, 77)) + line(Point(53, 75), Point(53, 77))
    let mouth = line(Point(44, 82), Point(46, 84), Point(48, 82), Point(50, 84), Point(52, 82))
    let left = line(Point(31, 78), Point(25, 76)) + line(Point(31, 82), Point(25, 83))
    let right = line(Point(65, 78), Point(71, 76)) + line(Point(65, 82), Point(71, 83))
    let points = ears + arc(48, 78, 13.4, -0.73...3.87, 46) + eyes + mouth + left + right
    return FingerDrawing(points: points.map { Point($0.x, $0.y - 6) })
  }()

  private static let face: FingerDrawing = {
    let eyes = line(Point(43, 68), Point(43, 72)) + line(Point(53, 68), Point(53, 72))
    return FingerDrawing(
      points: arc(48, 74, 14, -1.9...4.6, 62) + eyes + arc(48, 74, 8, 0.3...2.84, 16))
  }()
}
