import CoreGraphics
import Foundation
import QuartzCore

/// The colours of a start on this screen, light or dark.
struct LaunchColors: Equatable {
  /// The plain background iOS shows before the app.
  let paper: LaunchColor
  /// The app's accent colour.
  let tint: LaunchColor
  let ink: LaunchColor
  let quiet: LaunchColor
  let isDark: Bool

  /// A letter that was only just lit, or still falls.
  var pale: LaunchColor { LaunchColor(isDark ? 0xE4E1FF : 0xABA5F5) }
}

/// A line of text, drawn once.
struct LaunchType {
  let picture: CGImage
  let size: CGSize
  /// From its top.
  let baseline: Double
}

/// The layers of a start of the app, and how they move (decision 0011): every value of a layer is a function of the
/// seconds since the first frame, worked out ahead for as long as the cover can stand, and run by the system's render
/// process. So it goes on while the app is busy, which it is just then, and costs it nothing.
@MainActor
final class LaunchStage {
  /// Everything. Its owner puts it on the screen.
  let layer = CALayer()
  /// What a joke's way out takes away in cells: the sheet and the scene.
  let root = CALayer()
  /// The paper over the app, and what is written on it.
  let sheet = CALayer()
  let paper = CALayer()
  let words = CALayer()
  /// The planet and what goes round it.
  let scene = CALayer()
  /// What stands over the rest while that goes.
  let top = CALayer()
  let colors: LaunchColors
  /// The screen, in the points of `LaunchPlace`.
  private(set) var screen = CGRect.zero
  /// What it was made for.
  private(set) var filled = CGSize.zero
  /// How large everything is drawn.
  private var scale = 1.0
  /// The largest texts grow with the user's text size, up to this.
  let textScale: Double
  private let typeset:
    (_ text: String, _ size: Double, _ isBold: Bool, _ color: LaunchColor, _ width: Double) -> LaunchType?
  /// Nothing moves: each value is the one of this moment.
  private let stillAt: Double?
  /// When the first frame came, on the clock of `CACurrentMediaTime`; 0: it is still to come, and what is set until
  /// then begins with it.
  var began = 0.0

  /// How long the cover can stand and go at most: so far the values are worked out.
  nonisolated static let life = 3.6
  /// No text is smaller on the screen, also not where everything is.
  static let smallestText = 11.0
  /// Values for a second. The drawings step like the cells they are made of.
  private static let rate = 60.0

  init(
    colors: LaunchColors, textScale: Double = 1, stillAt: Double? = nil,
    typeset: @escaping (String, Double, Bool, LaunchColor, Double) -> LaunchType?
  ) {
    (self.colors, self.textScale, self.stillAt, self.typeset) = (colors, textScale, stillAt, typeset)
    paper.backgroundColor = colors.paper.cgColor
    (scene.zPosition, top.zPosition) = (1, 2)
    layer.addSublayer(root)
    layer.addSublayer(top)
    root.addSublayer(sheet)
    root.addSublayer(scene)
    sheet.addSublayer(paper)
    sheet.addSublayer(words)
  }

  /// Puts the middle of the drawing a little over the middle of the screen, on whole points. On a phone that lies on
  /// its side everything is a little smaller.
  func fill(_ size: CGSize) {
    filled = size
    scale = size.height < 600 ? 0.75 : 1
    let room = CGSize(width: size.width / scale, height: size.height / scale)
    let middle = CGPoint(x: (room.width / 2).rounded(.down), y: (room.height / 2).rounded(.down) - 26)
    screen = CGRect(origin: CGPoint(x: LaunchPlace.x - middle.x, y: LaunchPlace.y - middle.y), size: room)
    layer.bounds = screen
    layer.position = CGPoint(x: size.width / 2, y: size.height / 2)
    layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
    for layer in [root, sheet, words, scene, top] { (layer.frame, layer.bounds) = (screen, screen) }
    paper.frame = screen
  }

  /// Everything together goes from light to nothing, or comes, whether or not anything else moves.
  func fade(from: Float, to: Float, _ stretch: Stretch, _ layers: [CALayer]) {
    let animation = CABasicAnimation(keyPath: "opacity")
    (animation.fromValue, animation.toValue) = (from, to)
    animation.beginTime = began == 0 ? 0 : began + stretch.start
    animation.duration = stretch.length
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    animation.fillMode = .both
    animation.isRemovedOnCompletion = false
    for layer in layers {
      layer.opacity = to
      layer.add(animation, forKey: "opacity")
    }
  }

  // MARK: - Moving

  /// A stretch of time, in seconds since the first frame.
  struct Stretch {
    let start: Double
    let length: Double
    /// From the first frame on, as long as the cover can stand.
    static let all = Stretch(start: 0, length: life)

    /// Until a start that comes together in `seconds` stands: what does not move after that is worked out no further.
    static func intro(_ seconds: Double) -> Stretch { Stretch(start: 0, length: seconds * 1.2 + 0.1) }

    /// How far it is at `time`, 0 to 1.
    func part(_ time: Double) -> Double { time.part(start, start + length) }
  }

  /// Lets a value of `layer`, by its key path, go as `value` says for each moment of `stretch`, and keeps the last one.
  /// `stepped`: one value after another without a way between.
  func play<Value: Equatable>(
    _ layer: CALayer, _ keyPath: String, _ stretch: Stretch, stepped: Bool = false, _ value: (Double) -> Value
  ) {
    if let stillAt { return layer.setValue(value(stillAt), forKeyPath: keyPath) }
    let steps = max(Int((stretch.length * Self.rate).rounded(.up)), 1)
    let all = (0...steps).map { value(stretch.start + min(Double($0) / Self.rate, stretch.length)) }
    // Only where it changes.
    let kept = all.indices.filter { index in
      index == 0 || index == steps && !stepped
        || all[index] != all[index - 1] || !stepped && all[index] != all[index + 1]
    }
    layer.setValue(all[steps], forKeyPath: keyPath)
    // One that was there goes on otherwise.
    guard kept.count > (stepped ? 1 : 2) || all[0] != all[steps] else { return layer.removeAnimation(forKey: keyPath) }
    let animation = CAKeyframeAnimation(keyPath: keyPath)
    animation.values = kept.map { all[$0] }
    let times = kept.map { NSNumber(value: Double($0) / Double(steps)) }
    animation.keyTimes = stepped ? times + [1] : times
    animation.calculationMode = stepped ? .discrete : .linear
    animation.beginTime = began == 0 ? 0 : began + stretch.start
    animation.duration = Double(steps) / Self.rate
    animation.fillMode = .both
    animation.isRemovedOnCompletion = false
    animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)
    layer.add(animation, forKey: keyPath)
  }

  func fade(_ layer: CALayer, _ stretch: Stretch, _ alpha: (Double) -> Double) {
    play(layer, "opacity", stretch) { Float(alpha($0).unit) }
  }

  func show(_ layer: CALayer, _ stretch: Stretch, _ isShown: (Double) -> Bool) {
    play(layer, "opacity", stretch, stepped: true) { isShown($0) ? Float(1) : 0 }
  }

  func move(_ layer: CALayer, _ stretch: Stretch, stepped: Bool = false, _ place: (Double) -> CGPoint) {
    play(layer, "position", stretch, stepped: stepped, place)
  }

  func size(_ layer: CALayer, _ stretch: Stretch, _ scale: (Double) -> Double) {
    play(layer, "transform.scale", stretch, stepped: true) { CGFloat(scale($0)) }
  }

  /// Which of its faces a planet shows.
  func turn(_ planet: CALayer, _ stretch: Stretch, _ face: (Double) -> Double) {
    play(planet, "contentsRect", stretch, stepped: true) { time in
      let index = Int((face(time) + 1e-6).rounded(.down).wrapped(Double(TurningPlanet.faces)))
      return CGRect(
        x: CGFloat(index) / CGFloat(TurningPlanet.faces), y: 0, width: 1 / CGFloat(TurningPlanet.faces), height: 1)
    }
  }

  // MARK: - Drawing

  /// The planet of the app, around its middle.
  func planet() -> CALayer {
    let layer = picture(TurningPlanet.strip, size: CGSize(width: LaunchPlace.planet, height: LaunchPlace.planet))
    layer.contentsRect = CGRect(x: 0, y: 0, width: 1 / CGFloat(TurningPlanet.faces), height: 1)
    layer.position = LaunchPlace.middle
    return layer
  }

  /// A picture in cells, each a sharp square.
  func picture(_ image: CGImage?, size: CGSize) -> CALayer {
    let layer = CALayer()
    layer.bounds.size = size
    layer.contents = image
    (layer.magnificationFilter, layer.minificationFilter) = (.nearest, .nearest)
    return layer
  }

  func dot(_ side: Double, _ color: LaunchColor) -> CALayer {
    let layer = CALayer()
    layer.bounds.size = CGSize(width: side, height: side)
    layer.backgroundColor = color.cgColor
    return layer
  }

  /// Rectangles of one colour, around the layer's place.
  func shape(_ rects: [CGRect], _ color: LaunchColor) -> CAShapeLayer {
    let layer = CAShapeLayer()
    let path = CGMutablePath()
    path.addRects(rects)
    (layer.path, layer.fillColor) = (path, color.cgColor)
    return layer
  }

  /// A square without its corners, as round as a few cells can be.
  func moon(_ side: Double = LaunchOrbit.moon, _ color: LaunchColor? = nil) -> CAShapeLayer {
    let (corner, half) = (max((side / 4).rounded(.down), 1), side / 2)
    return shape(
      [
        CGRect(x: corner - half, y: -half, width: side - corner * 2, height: side),
        CGRect(x: -half, y: corner - half, width: corner, height: side - corner * 2),
        CGRect(x: half - corner, y: corner - half, width: corner, height: side - corner * 2),
      ], color ?? colors.tint)
  }

  /// What a drawing in cells looks like at each moment of `stretch`: `draw` is asked when `key` changes, or once.
  /// `cell`: the size of one of them; `origin`: where the first one's corner stands.
  func film(
    columns: Int, rows: Int, cell: CGSize = CGSize(width: LaunchPlace.cell, height: LaunchPlace.cell),
    at origin: CGPoint, _ stretch: Stretch, key: (Double) -> Int = { _ in 0 }, draw: (Double, inout LaunchCells) -> Void
  ) -> CALayer {
    var cells = LaunchCells(columns: columns, rows: rows)
    var parts: [Int: Int] = [:]
    let steps = stillAt == nil ? Int((stretch.length * Self.rate).rounded(.up)) : 0
    var last: Int?
    for step in 0...steps {
      let time = stillAt ?? stretch.start + min(Double(step) / Self.rate, stretch.length)
      let name = key(time)
      guard name != last else { continue }
      last = name
      if parts[name] == nil { parts[name] = cells.add { draw(time, &$0) } }
    }
    let size = CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows))
    let layer = picture(cells.picture, size: size)
    layer.position = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
    play(layer, "contentsRect", stretch, stepped: true) { cells.part(parts[key($0)] ?? 0) }
    return layer
  }

  /// A text under the drawing, its lines in the middle of the screen.
  func text(
    _ text: String, _ size: Double, isBold: Bool = false, _ color: LaunchColor? = nil, at line: LaunchLine
  ) -> CALayer {
    let layer = CALayer()
    let grown = max(textScale, Self.smallestText / (size * scale))
    guard let type = typeset(text, size * grown, isBold, color ?? colors.quiet, max(Double(screen.width) - 48, 100))
    else { return layer }
    layer.contents = type.picture
    layer.bounds.size = type.size
    let baseline = line.block + (line.baseline - line.block) * grown
    layer.position = CGPoint(x: LaunchPlace.x, y: baseline - type.baseline + Double(type.size.height) / 2)
    return layer
  }
}

/// Where a line of text stands at the usual text size. It grows from `block` down, with what stands above it there.
struct LaunchLine {
  let baseline: Double
  let block: Double
}
