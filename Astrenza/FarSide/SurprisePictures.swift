import AstrenzaDesign
import QuartzCore
import UIKit

/// The little pictures of "What was found": one moment of each surprise's own drawing, made when it is first seen
/// there. Nothing moves on that page.
@MainActor
final class SurprisePictures {
  static let side: CGFloat = 72

  private struct Look: Hashable {
    let surprise: AppSurprise
    let isDark: Bool
    let accent: Accent
    let isShape: Bool
  }

  private var made: [Look: UIImage] = [:]
  /// Whose planet the one with the user's own shows.
  private let account: String?

  init(account: String?) { self.account = account }

  /// `isShape`: only what is of it, without a ground, for its shadow.
  func picture(of surprise: AppSurprise, isDark: Bool, in accent: Accent, isShape: Bool) -> UIImage {
    let look = Look(surprise: surprise, isDark: isDark, accent: accent, isShape: isShape)
    if let picture = made[look] { return picture }
    let traits = UITraitCollection {
      $0.userInterfaceStyle = isDark ? .dark : .light
      $0.accent = accent
    }
    let picture = UIGraphicsImageRenderer(size: CGSize(width: Self.side, height: Self.side)).image { context in
      Drawing(context: context.cgContext, traits: traits, account: account, isShape: isShape).draw(surprise)
    }
    made[look] = picture
    return picture
  }

  /// Draws into a square of `side` points.
  @MainActor
  private struct Drawing {
    let context: CGContext
    let traits: UITraitCollection
    let account: String?
    let isShape: Bool

    private var tint: CGColor { PlanetTint(traits).color.cgColor }

    func draw(_ surprise: AppSurprise) {
      if let show = LaunchShow.all.first(where: { AppSurprise($0) == surprise }) { return draw(show) }
      if let opening = LaunchOpening.allCases.first(where: { AppSurprise($0) == surprise }) { return draw(opening) }
      if let drawing = PullDrawing.all.first(where: { AppSurprise(pull: $0.name) == surprise }) {
        return draw(drawing)
      }
      if let kind = PlanetKind.all.first(where: { AppSurprise(planet: $0.name) == surprise }) {
        return zoom(0.78) { draw(kind.draw(.regular)(PlanetTint(traits)), hasEyes: false) }
      }
      switch surprise {
      case .riceCake: draw(.start(.stars), hasRiceCake: true)
      case .pullStars: zoom(1) { drawStars() }
      case .eyes: zoom(1.3) { draw(.today(.regular), hasEyes: true) }
      default: drawSmall(surprise)
      }
    }

    private func drawSmall(_ surprise: AppSurprise) {
      switch surprise {
      case .heartPlanet: zoom(2.6) { draw(.heartPlanet, at: 0.1) }
      case .heartMoon:
        zoom(1.9) {
          draw(.heartMoon(isBehind: true), at: 0.2)
          symbol("heart.fill", .systemPink)
          draw(.heartMoon(isBehind: false), at: 0.2)
        }
      case .repostMoon:
        zoom(1.9) {
          symbol("arrow.2.squarepath", .systemGreen)
          draw(.repostMoon, at: 0.36)
        }
      case .linePlanet: zoom(1.6) { drawLine() }
      case .moonsLand: zoom(2.6) { draw(.moonsLand, at: 0.15) }
      case .flag: zoom(0.74) { draw(.flag, at: 0) }
      case .envelope: zoom(0.78) { draw(.envelope, at: 0) }
      case .fingerDrawing, .marshmallow, .rabbit: zoom(1) { drawChill(surprise) }
      default: break
      }
    }

    // MARK: - The start

    private static let starts: [String: Cut] = [
      "light": Cut(0.3, 300, 24), "stars": Cut(0.26, 300, 24), "moon": Cut(0.36, 300, 24), "icon": Cut(0.2, 220, 0),
      "race": Cut(0.7, 290, -26), "blazing": Cut(0.2, 330, -40), "over": Cut(0.11, 330, 0), "own": Cut(0.8, 270, 0),
      "tonight": Cut(1.2, 270, 0), "nightcap": Cut(0.9, 270, 0), "sunrise": Cut(1.3, 330, 0),
    ]

    private func draw(_ show: LaunchShow, hasRiceCake: Bool = false) {
      let moment = hasRiceCake ? Cut(1.2, 290, -30) : Self.starts[show.name] ?? Cut(1, 300, 0)
      let stage = stage(at: moment.time)
      stage.paper.isHidden = true
      switch show {
      case .start(let start):
        _ = start.parts(on: stage, intro: 0.6, face: 5, .pixelPlanet, hasRiceCake: hasRiceCake)
      case .joke(let joke):
        var plan = LaunchPlan(show: show, stands: 1, intro: 0.6, account: account)
        plan.played = LaunchPlan.Played(seconds: nil)
        if joke.drawing(on: stage, plan) == nil { stage.scene.addSublayer(stage.planet()) }
        stage.words.isHidden = true
      }
      // The sky of the sunrise; the picture has a ground of its own.
      for layer in stage.sheet.sublayers ?? [] { layer.backgroundColor = nil }
      render(stage, side: moment.side, below: moment.below)
    }

    private func draw(_ opening: LaunchOpening) {
      let begins = 1.0
      let part = [.ripple: 0.34, .slit: 0.5, .pill: 0.62, .land: 0.55][opening] ?? 0.5
      let stage = stage(at: begins + opening.seconds * part)
      let parts = LaunchStart.light.parts(on: stage, intro: 0.6, face: 5, .pixelPlanet)
      opening.open(
        stage, parts, LaunchStage.Stretch(start: begins, length: opening.seconds),
        pill: CGRect(x: 320, y: 262, width: 58, height: 30))
      // Home, as far as it can be seen.
      if !isShape {
        context.setFillColor(tint.copy(alpha: 0.35) ?? tint)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
      }
      render(stage, side: 340, below: 0)
    }

    private func stage(at time: Double) -> LaunchStage {
      let stage = LaunchStage(
        colors: LaunchColors(traits, tint: .appAccent), stillAt: time, typeset: { _, _, _, _, _ in nil })
      stage.fill(CGSize(width: LaunchPlace.x * 2, height: 844))
      return stage
    }

    private var side: CGFloat { SurprisePictures.side }

    private func render(_ stage: LaunchStage, side: Double, below: Double) {
      let page = CALayer()
      page.bounds.size = stage.filled
      page.addSublayer(stage.layer)
      Self.hideWhatHasNoSize(page)
      context.saveGState()
      context.scaleBy(x: self.side / side, y: self.side / side)
      context.translateBy(x: side / 2 - LaunchPlace.x, y: side / 2 - LaunchPlace.y - below)
      page.render(in: context)
      context.restoreGState()
    }

    /// `render(in:)` draws a layer without any size as if it had one.
    private static func hideWhatHasNoSize(_ layer: CALayer) {
      if layer.transform.m11 == 0 { layer.isHidden = true }
      for part in layer.sublayers ?? [] { hideWhatHasNoSize(part) }
    }

    // MARK: - The others

    /// Everything in `draw` is round the middle of the square, this much larger than in the app.
    private func zoom(_ scale: CGFloat, _ draw: () -> Void) {
      context.saveGState()
      context.translateBy(x: side / 2, y: side / 2)
      context.scaleBy(x: scale, y: scale)
      context.interpolationQuality = .none
      draw()
      context.restoreGState()
    }

    private func draw(_ drawing: PullDrawing) {
      context.saveGState()
      let open: CGFloat = 84
      context.scaleBy(x: side / open, y: side / open)
      context.translateBy(x: open / 2, y: 0)
      context.setShouldAntialias(false)
      drawing.draw(PullCanvas(context: context, open: open, tint: tint, isOnPicture: false), 0.62)
      context.restoreGState()
    }

    private func drawStars() {
      planet()
      context.setFillColor(PullStarsView.color(isDark: traits.userInterfaceStyle == .dark))
      for star in PullStarsView.stars {
        let half = star.isSmall ? 1.0 : 2.0
        context.fill(CGRect(x: star.place.x + 1 - half, y: star.place.y + 1 - half, width: half * 2, height: half * 2))
      }
    }

    /// The planet of today, its middle at `below`.
    private func planet(below: CGFloat = 0) {
      PullCanvas(context: context, open: 0, tint: tint, isOnPicture: false).planet(at: below, face: 0)
    }

    /// The moon stands before the planet's side.
    private func draw(_ scene: PlanetScene, hasEyes: Bool) {
      let orbit = LoadingPlanet.Size.regular.orbit
      let step = scene.way.count * 3 / 8
      func dots(isBehind: Bool) {
        context.setAlpha(CGFloat(scene.light))
        context.setFillColor(tint)
        context.addPath(orbit.path(of: scene.dots.filter { $0.isBehind == isBehind }))
        context.fillPath()
        context.setAlpha(1)
      }
      dots(isBehind: true)
      picture(scene.ball, step)
      if hasEyes, let eyes = PlanetEyes.open {
        let cell = LoadingPlanet.Size.regular.cell
        draw(eyes, CGRect(x: -5.5 * cell, y: -2.5 * cell, width: 11 * cell, height: 4 * cell))
      }
      dots(isBehind: false)
      if let trail = scene.trail { picture(trail, step) }
      let place = scene.way[step].point
      context.translateBy(x: place.x, y: place.y)
      if let guest = scene.guest {
        picture(guest, step)
      } else {
        context.setFillColor(tint)
        context.addPath(LoadingPlanetView.round(orbit.moon))
        context.fillPath()
      }
    }

    private func picture(_ strip: PlanetStrip, _ step: Int) {
      guard let all = strip.picture else { return }
      let part = strip.parts[step % strip.parts.count]
      let (wide, high) = (CGFloat(all.width), CGFloat(all.height))
      let cut = CGRect(
        x: (part.minX * wide).rounded(), y: (part.minY * high).rounded(), width: (part.width * wide).rounded(),
        height: (part.height * high).rounded())
      guard let one = all.cropping(to: cut) else { return }
      draw(
        one,
        CGRect(x: -strip.size.width / 2, y: -strip.size.height / 2, width: strip.size.width, height: strip.size.height))
    }

    private func draw(_ picture: CGImage, _ frame: CGRect) { UIImage(cgImage: picture).draw(in: frame) }

    /// A moment of a drawing that has its place in the app over something else.
    private func draw(_ drawing: SurpriseDrawing, at time: Double) {
      let middle = CALayer()
      drawing.drawStill(middle, traits, at: time)
      middle.render(in: context)
    }

    private func drawChill(_ surprise: AppSurprise) {
      guard let picture = ChillFound.picture(of: surprise, isShape: isShape) else { return }
      draw(picture, CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
    }

    private func symbol(_ name: String, _ color: UIColor) {
      let look = UIImage.SymbolConfiguration(pointSize: 15)
      guard let symbol = UIImage(systemName: name, withConfiguration: look) else { return }
      symbol.withTintColor(color.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
        .draw(at: CGPoint(x: -symbol.size.width / 2, y: -symbol.size.height / 2))
    }

    /// The planet looks over the lower edge of a line.
    private func drawLine() {
      let line = CGRect(x: -19, y: -13, width: 38, height: 26)
      context.addPath(CGPath(roundedRect: line, cornerWidth: 13, cornerHeight: 13, transform: nil))
      context.clip()
      context.setFillColor(tint.copy(alpha: 0.2) ?? tint)
      context.fill(line)
      planet(below: 14)
    }
  }
}

/// The moment that shows best what a start is, and how much of the page is seen: a square round a place under the
/// planet's middle.
private struct Cut {
  let time: Double
  let side: Double
  let below: Double

  init(_ time: Double, _ side: Double, _ below: Double) {
    (self.time, self.side, self.below) = (time, side, below)
  }
}
