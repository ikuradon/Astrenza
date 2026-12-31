import CoreGraphics
import QuartzCore

/// The eyes the planet opens when a wait gets long (docs/spec.md, "Small surprises"): they look after the moon, and
/// blink. One layer over the planet, whose pictures are made once.
@MainActor
struct PlanetEyes {
  /// After how long they are there, still shut, and after how long they open, in seconds.
  static let (comes, opens) = (5.0, 5.4)
  /// How long each gaze lasts.
  static let step = 0.05
  /// How far they look to a side, in cells of the planet.
  private static let far = 2

  /// Where they look, in cells of the planet.
  struct Gaze {
    let across: Int
    let down: Int
    let isShut: Bool
  }

  /// Every gaze, open and then shut: from the left to the right, straight on and then down.
  private static let looks: LaunchCells = {
    var cells = LaunchCells(columns: 11, rows: 4)
    for isShut in [false, true] {
      for down in 0...1 {
        for across in -far...far {
          _ = cells.add { cells in
            for eye in [2, 7] {
              for column in 0..<2 {
                if isShut {
                  cells.set(eye + across + column, down + 2, lid)
                } else {
                  for row in 0..<3 {
                    cells.set(eye + across + column, down + row, (column, row) == (0, 0) ? .cloud : lid)
                  }
                }
              }
            }
          }
        }
      }
    }
    return cells
  }()
  private static let picture = looks.picture
  private static let lid = LaunchColor(0x3A1540)

  private static func part(_ gaze: Gaze) -> CGRect {
    let wide = far * 2 + 1
    return looks.part((gaze.isShut ? wide * 2 : 0) + gaze.down * wide + gaze.across + far)
  }

  /// Open, looking after the moon.
  static var open: CGImage? {
    guard let picture else { return nil }
    let part = part(Gaze(across: 1, down: 1, isShut: false))
    let (width, height) = (CGFloat(picture.width), CGFloat(picture.height))
    return picture.cropping(
      to: CGRect(x: part.minX * width, y: part.minY * height, width: part.width * width, height: part.height * height)
        .integral)
  }

  let layer = CALayer()

  init(cell: CGFloat) {
    layer.bounds.size = CGSize(width: 11 * cell, height: 4 * cell)
    // The planet's middle is the middle of a cell.
    layer.position = CGPoint(x: 0, y: -cell / 2)
    layer.magnificationFilter = .nearest
    layer.minificationFilter = .nearest
    layer.contents = Self.picture
    layer.zPosition = 2.5
    layer.isHidden = true
  }

  /// The gazes from the moment they open on, for two of the moon's ways round.
  static func gazes(at scene: PlanetScene, of orbit: PlanetOrbit) -> [Gaze] {
    let count = Int((scene.lap * 2 / step).rounded())
    let shut = [44..<47, (count - 9)..<(count - 6), (count - 2)..<(count + 1)]
    return (0..<count).map { index in
      let turn = (opens + Double(index) * step) / scene.lap
      let place = scene.way[Int(turn.truncatingRemainder(dividingBy: 1) * Double(scene.way.count))]
      return Gaze(
        across: place.isBehind ? 0 : Int((place.point.x / orbit.width * CGFloat(far)).rounded()),
        down: !place.isBehind && place.point.y > orbit.height / 2 ? 1 : 0,
        isShut: index == 0 || shut.contains { $0.contains(index) })
    }
  }

  /// Lets them come once `scene` has turned for a while, which it begins to in `delay` seconds.
  func wait(for scene: PlanetScene, of orbit: PlanetOrbit, after delay: Double) {
    let gazes = Self.gazes(at: scene, of: orbit).map(Self.part)
    layer.isHidden = false
    layer.contentsRect = gazes[0]
    MovingView.come(layer, after: delay + Self.comes)
    MovingView.turn(layer, through: ["contentsRect": gazes], lasting: scene.lap * 2, after: delay + Self.opens)
  }

  func close() {
    layer.isHidden = true
    layer.removeAllAnimations()
  }
}
