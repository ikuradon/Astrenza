import CoreGraphics
import QuartzCore

/// The planet of the account shown as it turns, drawn at the end of an earlier start (`LaunchOwnPlanet`).
struct LaunchTurningPlanet {
  /// Its faces on a whole turn, one below the other.
  let strip: CGImage
  let faces: Int
  /// How many pixels a face is wide, and how many of them are the planet.
  let side: Int
  let diameter: Int
  /// How many of them its avatar shows.
  let avatar: Int
  /// The sky there.
  let sky: LaunchColor

  static let faces = 48
}

/// The app's planet turns round, and its other side is the planet of the user's own key. It lands on their picture.
@MainActor
struct OwnPlanetJoke: LaunchDrawing {
  private let stage: LaunchStage
  private let own: LaunchTurningPlanet
  private let system: LaunchSystem
  /// Everything that goes to the picture in the end.
  private let whole = CALayer()
  private let planet: CALayer
  private let text: CALayer
  /// The width of a pixel of the user's planet, which is as large as the app's.
  private let pixel: Double

  init(_ stage: LaunchStage, own: LaunchTurningPlanet) {
    (self.stage, self.own) = (stage, own)
    pixel = (LaunchPlace.planet * 3 / Double(own.diameter)).rounded() / 3
    let (all, screen) = (LaunchStage.Stretch.all, stage.screen)
    whole.bounds = screen
    whole.anchorPoint = CGPoint(
      x: (LaunchPlace.x - screen.minX) / screen.width, y: (LaunchPlace.y - screen.minY) / screen.height)
    whole.position = LaunchPlace.middle
    stage.top.addSublayer(whole)

    let come = { (time: Double) in time.part(0, 0.14) }
    system = LaunchSystem(stage, in: whole)
    system.light(all) { time, _ in 0.45 * time.part(0.1, 0.3) }
    system.go(all) { (0.1 + LaunchOrbit.lap(max($0 - 0.2, 0))).wrapped(1) }
    stage.fade(system.moon, all) { $0.part(0.1, 0.25) }

    let turned = { (time: Double) in time.part(0.1, 0.62).soft }
    let front = stage.planet()
    stage.turn(front, all) { Self.turned($0) * Double(TurningPlanet.side) }
    stage.size(front, all) { come($0).out.mix(5, 8).snapped(1) / 8 }
    stage.play(front, "opacity", all) { turned($0) < 1 ? Float(come($0)) : 0 }
    front.zPosition = LaunchSystem.Depth.body
    whole.addSublayer(front)

    let side = Double(own.side) * pixel
    planet = stage.picture(own.strip, size: CGSize(width: side, height: side))
    planet.position = LaunchPlace.middle
    stage.play(planet, "opacity", all) { turned($0) > 0 ? Float(come($0)) : 0 }
    planet.zPosition = LaunchSystem.Depth.body
    whole.addSublayer(planet)
    // It comes from the left, as the near side of a ball does.
    let sky = own.diameter + 8
    let half = Double(own.side) / 2
    planet.mask = stage.film(
      columns: own.side, rows: own.side, cell: CGSize(width: pixel, height: pixel), at: .zero, all,
      key: { turned($0) < 1 ? Int(($0 * 60).rounded()) : -1 },
      draw: { time, cells in
        let part = turned(time) < 1 ? turned(time) : 2
        for row in 0..<own.side {
          let down = Double(row) + 0.5 - half
          let across = max(Double(sky * sky) / 4 - down * down, 0).squareRoot() * 2
          guard across > 0 else { continue }
          let shown = part * (1 - 4 / across) + 4 / across
          for column in 0..<own.side where (Double(column) + 0.5 - half) / across + 0.5 <= shown {
            cells.set(column, row, .cloud)
          }
        }
      })
    text = stage.text(
      String(localized: "Your very own planet"), 15,
      at: LaunchLine(baseline: LaunchPlace.y + 126, block: LaunchPlace.y + 112))
    stage.fade(text, all) { $0.part(0.55, 0.67) }
    stage.words.addSublayer(text)
    show(all, Self.turned)
  }

  /// In widths of the planet: two are a whole turn.
  private static func turned(_ time: Double) -> Double {
    time.part(0.1, 0.62).soft + max(time - 0.5, 0) * 0.5 * time.part(0.5, 0.9).soft
  }

  private func show(_ stretch: LaunchStage.Stretch, _ turned: @escaping (Double) -> Double) {
    let faces = own.faces
    stage.play(planet, "contentsRect", stretch, stepped: true) { time in
      let face = Int((turned(time) / 2 * Double(faces)).rounded()) % faces
      return CGRect(x: 0, y: CGFloat(face) / CGFloat(faces), width: 1, height: 1 / CGFloat(faces))
    }
  }

  var waiting: LaunchLine { LaunchLine(baseline: LaunchPlace.y + 188, block: LaunchPlace.y + 112) }

  func leave(_ stretch: LaunchStage.Stretch) { leave(stretch, to: nil) }

  /// Makes itself small and lands on `picture`, the account's in Home, with the face that one has.
  func leave(_ stretch: LaunchStage.Stretch, to picture: CGRect?) {
    guard let picture else { return stage.fade(stage.layer, stretch) { 1 - stretch.part($0).soft } }
    let last = Self.turned(stretch.start)
    show(stretch) { stretch.part($0).soft.mix(last, (last / 2).rounded(.up) * 2) }
    // The app's planet is behind the user's by now, or goes at once.
    stage.fade(stage.sheet, stretch) { 1 - stretch.part($0).part(0.1, 0.75).soft }
    stage.fade(text, stretch) { 1 - stretch.part($0).part(0, 0.2) }
    // The sky of the picture comes round it as it lands.
    let sky = stage.dot(1, own.sky)
    (sky.position, sky.zPosition) = (LaunchPlace.middle, LaunchSystem.Depth.body - 0.5)
    whole.addSublayer(sky)
    let wide = { (time: Double) in
      stretch.part(time).part(0.6, 1).soft.mix(Double(own.diameter), Double(own.avatar)) * pixel
    }
    stage.play(sky, "bounds.size", stretch) { CGSize(width: wide($0), height: wide($0)) }
    // In the outline that one has there.
    let corner = AppPreferences.shared.avatars.corner(of: picture.width) / max(picture.width, 1)
    stage.play(sky, "cornerRadius", stretch) { CGFloat(wide($0)) * corner }
    let left = { (time: Double) in 1 - stretch.part(time).part(0.3, 0.7) }
    system.light(stretch) { time, _ in 0.45 * left(time) }
    stage.fade(system.moon, stretch, left)
    let scale = picture.width / (Double(own.avatar) * pixel)
    stage.play(whole, "transform.scale", stretch) { CGFloat(pow(scale, stretch.part($0).soft)) }
    stage.move(whole, stretch) { time in
      let part = stretch.part(time).soft
      return CGPoint(
        x: part.mix(LaunchPlace.x, picture.midX), y: pow(part, 1.25).mix(LaunchPlace.y, picture.midY))
    }
  }
}
