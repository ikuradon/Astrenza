import CoreGraphics
import QuartzCore

/// The screen in cells, on the planet's own grid, for what comes apart in them.
struct LaunchGrid {
  struct Cell {
    /// The middle of it.
    let x: Double
    let y: Double
    let column: Int
    let row: Int

    var grain: Double { LaunchGrain.coarse(column, row) }
  }

  let columns: Range<Int>
  let rows: Range<Int>

  init(_ screen: CGRect) {
    columns = Int(((screen.minX + 1) / 8).rounded(.down))..<Int(((screen.maxX + 1) / 8).rounded(.up))
    rows = Int((screen.minY / 8).rounded(.down))..<Int((screen.maxY / 8).rounded(.up))
  }

  var origin: CGPoint { CGPoint(x: columns.lowerBound * 8 - 1, y: rows.lowerBound * 8) }

  func cell(_ column: Int, _ row: Int) -> Cell {
    Cell(x: Double(column) * 8 + 3, y: Double(row) * 8 + 4, column: column, row: row)
  }
}

extension LaunchStage {
  /// A picture of the screen in cells for each moment of `stretch`; `part`: how far that is, 0 to 1.
  func grid(_ stretch: Stretch, _ draw: (_ part: Double, _ grid: LaunchGrid, _ cells: inout LaunchCells) -> Void)
    -> CALayer
  {
    let grid = LaunchGrid(screen)
    return film(
      columns: grid.columns.count, rows: grid.rows.count, at: grid.origin, stretch,
      key: { Int((stretch.part($0) * 1_000).rounded()) }, draw: { draw(stretch.part($0), grid, &$1) })
  }

  /// Lets the cells of `layer` go for which `isGone` holds.
  func open(_ layer: CALayer, _ stretch: Stretch, _ isGone: (_ part: Double) -> (LaunchGrid.Cell) -> Bool) {
    layer.mask = grid(stretch) { part, grid, cells in
      let isGone = isGone(part)
      for row in grid.rows {
        for column in grid.columns where !isGone(grid.cell(column, row)) {
          cells.set(column - grid.columns.lowerBound, row - grid.rows.lowerBound, .cloud)
        }
      }
    }
  }

  /// From the planet's middle to the corner of the screen that is furthest from it.
  var reach: Double {
    hypot(
      max(LaunchPlace.x - screen.minX, screen.maxX - LaunchPlace.x),
      max(LaunchPlace.y - screen.minY, screen.maxY - LaunchPlace.y))
  }
}

/// How an everyday start gives way to Home, which stands still under it.
extension LaunchOpening {
  /// `pill`: the middle and the size of the unread count, in the points of `LaunchPlace`, for the moon that flies
  /// there.
  @MainActor
  func open(_ stage: LaunchStage, _ parts: LaunchParts, _ stretch: LaunchStage.Stretch, pill: CGRect?) {
    switch self {
    case .ripple: Self.ripple(stage, parts, stretch)
    case .slit: Self.slit(stage, parts, stretch)
    case .pill: Self.pill(stage, parts, stretch, to: pill ?? .zero)
    case .land: Self.land(stage, parts, stretch)
    }
  }

  /// The planet sinks, and its orbit spreads like a ripple: inside it is Home.
  @MainActor
  private static func ripple(_ stage: LaunchStage, _ parts: LaunchParts, _ stretch: LaunchStage.Stretch) {
    let (from, reach) = (parts.system.orbit, stage.reach + 32)
    let grown = { (part: Double) in pow(part.part(0.08, 1), 1.6) }
    let orbit = { (part: Double) in
      let grown = grown(part)
      return LaunchOrbit(
        width: grown.mix(from.width, reach), height: grown.mix(from.height, reach), tilt: from.tilt * (1 - grown))
    }
    stage.open(stage.sheet, stretch) { part in
      let (orbit, opened) = (orbit(part), part.part(0, 0.25))
      let (cosine, sine) = (cos(orbit.tilt), sin(orbit.tilt))
      return { cell in
        let (x, y) = (cell.x - LaunchPlace.x, cell.y - LaunchPlace.y)
        let (across, down) = (
          (x * cosine + y * sine) / (orbit.width - 4), (y * cosine - x * sine) / (orbit.height - 4)
        )
        return cell.grain < opened && across * across + down * down < 1
      }
    }
    for body in parts.body {
      stage.size(body, stretch) { time in
        let sunk = stretch.part(time).part(0.04, 0.56)
        return (sunk * sunk).mix(8, 0).snapped(1) / 8
      }
    }
    for (index, dot) in parts.system.dots.enumerated() {
      let turn = Double(index) / Double(LaunchOrbit.dots)
      stage.move(dot, stretch) { orbit(stretch.part($0)).way(turn).point }
      stage.size(dot, stretch) { grown(stretch.part($0)).mix(4, 8).snapped(1) / 4 }
      stage.fade(dot, stretch) { stretch.part($0).part(0, 0.3).mix(parts.light, 1) }
    }
    let moon = parts.system.moon
    stage.move(moon, stretch) { orbit(stretch.part($0)).way(parts.turn($0)).rounded.point }
    stage.size(moon, stretch) { grown(stretch.part($0)).mix(12, 20).snapped(1) / 12 }
    parts.follow(stage, stretch)
  }

  /// The screen opens along the orbit, up and down. The planet goes with the lower half, as the sun does.
  @MainActor
  private static func slit(_ stage: LaunchStage, _ parts: LaunchParts, _ stretch: LaunchStage.Stretch) {
    let (screen, orbit) = (stage.screen, parts.system.orbit)
    let (slope, half) = (tan(orbit.tilt), Double(screen.width) / 2)
    // Until nothing of either half is left, the planet on the lower one included.
    let edge = half * abs(slope) + 40
    let far = max(screen.maxY - LaunchPlace.y + max(edge, parts.height + 32), LaunchPlace.y - screen.minY + edge)
    let away = { (time: Double) in (pow(stretch.part(time).part(0.16, 1), 1.9) * far).snapped(1) }
    let flat = { (time: Double) in stretch.part(time).part(0, 0.34).out }
    let grid = LaunchGrid(screen)
    let edges = grid.columns.map { column in
      ((grid.cell(column, 0).x - LaunchPlace.x) * slope / 8).snapped(1) * 8 + LaunchPlace.y
    }
    stage.paper.isHidden = true
    for isUpper in [true, false] {
      let paper = stage.shape(
        zip(grid.columns, edges).map { column, edge in
          // The upper one reaches a little under the lower one, or Home would shine through where they meet.
          let (top, bottom) = isUpper ? (screen.minY, edge + 1) : (edge, screen.maxY)
          return CGRect(x: Double(column) * 8 - 1, y: top, width: 8, height: bottom - top)
        }, stage.colors.paper)
      stage.sheet.insertSublayer(paper, below: stage.words)
      stage.move(paper, stretch) { CGPoint(x: 0, y: isUpper ? -away($0) : away($0)) }
    }
    let words = stage.words.position
    stage.move(stage.words, stretch) { CGPoint(x: words.x, y: words.y + away($0)) }
    for body in parts.body {
      stage.move(body, stretch) { CGPoint(x: LaunchPlace.x, y: LaunchPlace.y + away($0)) }
    }
    let wide = max(1.8, half * 1.1 / orbit.width)
    for (index, dot) in parts.system.dots.enumerated() {
      let (isUpper, place) = (index >= LaunchOrbit.dots / 2, orbit.way(Double(index) / Double(LaunchOrbit.dots)))
      stage.move(dot, stretch) { time in
        let x = place.x * flat(time).mix(1, wide)
        let y = flat(time).mix(place.y, x * slope + (isUpper ? -4 : 4))
        return CGPoint(x: LaunchPlace.x + x, y: LaunchPlace.y + y + (isUpper ? -away(time) : away(time)))
      }
      stage.fade(dot, stretch) { flat($0).mix(parts.light, 1) }
    }
    let isBehind = orbit.place(parts.turn(stretch.start)).isBehind
    parts.system.moon.keep(depth: LaunchSystem.Depth.moon(isBehind: isBehind))
    stage.move(parts.system.moon, stretch) { time in
      let place = orbit.place(parts.turn(time)).point
      return CGPoint(x: place.x, y: place.y + (isBehind ? -away(time) : away(time)))
    }
  }

  /// The moon flies off to the top right and becomes the count of unread posts; the screen comes apart behind it.
  @MainActor
  private static func pill(
    _ stage: LaunchStage, _ parts: LaunchParts, _ stretch: LaunchStage.Stretch, to pill: CGRect
  ) {
    let orbit = parts.system.orbit
    let turn = parts.turn(stretch.start)
    let (start, now, next) = (orbit.place(turn), orbit.way(turn), orbit.way(turn + 0.01))
    let speed = hypot(next.x - now.x, next.y - now.y)
    // It leaves the way it was going.
    let bend = (x: start.x + (next.x - now.x) / speed * 90, y: start.y + (next.y - now.y) / speed * 90)
    let end = (x: pill.midX - LaunchPlace.x, y: pill.midY - LaunchPlace.y)
    let far = max(hypot(end.x, end.y), 1)
    let place = { (part: Double) in
      let left = 1 - part
      return CGPoint(
        x: LaunchPlace.x + left * left * start.x + 2 * left * part * bend.x + part * part * end.x,
        y: LaunchPlace.y + left * left * start.y + 2 * left * part * bend.y + part * part * end.y)
    }
    let flown = { (time: Double) in stretch.part(time).part(0, 0.8).soft }
    let landed = { (time: Double) in stretch.part(time).part(0.8, 1) }

    let along = { (x: Double, y: Double) in ((x - LaunchPlace.x) * end.x + (y - LaunchPlace.y) * end.y) / far }
    let corners = [stage.screen.minX, stage.screen.maxX].flatMap { x in
      [stage.screen.minY, stage.screen.maxY].map { along(x, $0) }
    }
    let (first, last) = ((corners.min() ?? 0) - 8, (corners.max() ?? 0) + 88)
    stage.open(stage.root, stretch) { part in
      let front = (part * (0.5 + part * 0.5)).mix(first, last)
      return { along($0.x, $0.y) + $0.grain * 72 < front }
    }
    parts.system.light(stretch) { time, _ in parts.light * (1 - stretch.part(time).part(0, 0.4)) }

    // Behind the planet it goes with the rest until it is half on its way, and then over everything.
    let isUnder = { (time: Double) in start.isBehind && flown(time) < 0.5 }
    parts.system.moon.keep(depth: LaunchSystem.Depth.moon(isBehind: start.isBehind))
    stage.move(parts.system.moon, stretch) { place(flown($0)) }
    stage.show(parts.system.moon, stretch, isUnder)
    let moon = stage.moon()
    stage.top.addSublayer(moon)
    stage.move(moon, stretch) { place(flown($0)) }
    stage.show(moon, stretch) { !isUnder($0) && landed($0) == 0 }
    for index in 1...5 {
      let dot = stage.dot(index < 3 ? 6 : 4, stage.colors.tint)
      stage.top.addSublayer(dot)
      let late = Double(index) * 0.055
      stage.move(dot, stretch) { place(max(flown($0) - late, 0)) }
      stage.play(dot, "opacity", stretch, stepped: true) { time in
        let isShown = !isUnder(time) && flown(time) > late && landed(time) < 1 - Double(index) * 0.16
        return isShown ? Float(0.65 - Double(index) * 0.1) : 0
      }
    }
    grow(stage, stretch, into: pill, landed)
  }

  /// The moon that has landed becomes the count.
  @MainActor
  private static func grow(
    _ stage: LaunchStage, _ stretch: LaunchStage.Stretch, into pill: CGRect, _ landed: @escaping (Double) -> Double
  ) {
    let count = stage.dot(1, stage.colors.tint)
    count.position = CGPoint(x: pill.midX, y: pill.midY)
    stage.top.addSublayer(count)
    let size = { (time: Double) in
      CGSize(width: landed(time).out.mix(12, pill.width), height: landed(time).out.mix(12, pill.height))
    }
    stage.play(count, "bounds.size", stretch) { size($0) }
    stage.play(count, "cornerRadius", stretch) { size($0).height / 2 }
    stage.fade(count, stretch) { landed($0) > 0 ? 1 - landed($0).part(0.45, 1) : 0 }
  }

  /// Welcome back: the planet comes near until it is the horizon, and sinks.
  @MainActor
  private static func land(_ stage: LaunchStage, _ parts: LaunchParts, _ stretch: LaunchStage.Stretch) {
    let screen = stage.screen
    let near = { (time: Double) in pow(stretch.part(time).part(0, 0.6), 1.8) }
    // Until nothing of it stands above the lower edge.
    let far = screen.maxY - LaunchPlace.y - 226 + parts.height * 4.5
    stage.open(stage.sheet, stretch) { part in
      let front = part.part(0.1, 0.95).mix(0, screen.height + 116)
      return { $0.y - screen.minY + $0.grain * 90 < front }
    }
    for body in parts.body {
      stage.size(body, stretch) { near($0).mix(8, 36).snapped(1) / 8 }
      stage.move(body, stretch) { time in
        let sunk = pow(stretch.part(time).part(0.45, 1), 1.7) * far
        return CGPoint(x: LaunchPlace.x, y: (LaunchPlace.y + near(time) * 250 + sunk).snapped(1))
      }
    }
    let left = { (time: Double) in 1 - stretch.part(time).part(0, 0.25) }
    parts.system.light(stretch) { time, _ in parts.light * left(time) }
    stage.move(parts.system.moon, stretch) { parts.system.orbit.place(parts.turn($0)).point }
    stage.size(parts.system.moon, stretch) { (left($0) * 6).snapped(1) / 6 }
    parts.follow(stage, stretch)
  }
}

extension CALayer {
  /// It stays where it is over and under the others.
  fileprivate func keep(depth: CGFloat) {
    removeAnimation(forKey: "zPosition")
    zPosition = depth
  }
}

extension LaunchParts {
  /// The moon goes on before and behind the planet, as it did.
  fileprivate func follow(_ stage: LaunchStage, _ stretch: LaunchStage.Stretch) {
    stage.play(system.moon, "zPosition", stretch, stepped: true) {
      LaunchSystem.Depth.moon(isBehind: system.orbit.place(turn($0)).isBehind)
    }
    stage.show(system.moon, stretch) { _ in true }
  }
}
