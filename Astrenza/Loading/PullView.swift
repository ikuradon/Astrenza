import AstrenzaDesign
import UIKit

/// The space that a pull opens above a list's first row, and the planet in it (`ListPull`). It takes no touch and says
/// nothing: whoever cannot see it is told in words.
final class PullView: UIView {
  private let shade = PullShadeView()
  private let canvas = PullCanvasView()
  private let planet = LoadingPlanetView(size: .regular)
  private let stars = PullStarsView()
  private let farSide: FarSide
  /// What this pull shows, until it was seen.
  private var surprise: AppSurprise?
  /// How much of what the pull waits for is there; nil: nobody knows.
  var share: () -> LoadingShare? = { nil }

  init(farSide: FarSide = .shared) {
    self.farSide = farSide
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    isHidden = true
    planet.isHidden = true
    for view in [shade, stars, canvas, planet] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// A pull begins, drawn as `drawing`.
  func begin(_ drawing: PullDrawing) {
    canvas.drawing = drawing
    surprise = AppSurprise(pull: drawing.name)
    // The one for "Reduce Motion" has none.
    stars.isHidden = drawing.name == PullDrawing.calm.name || !farSide.hasSurprises
    canvas.isHidden = false
    planet.isHidden = true
    isHidden = false
  }

  /// The finger was lifted beyond the threshold.
  func planetTakesOver() {
    planet.part = nil
    let slung = slung
    canvas.isHidden = true
    isHidden = false
    planet.takeOver(
      from: slung.map { LoadingPlanetView.Slung(planet: $0.planet - planet.center.y, moon: $0.moon - planet.center.y) })
    if let slung { LoadingPlanetView.flyHome(stars.layer, from: slung.planet - planet.center.y) }
    guard window != nil, !planet.beginsAsTheIcon else { return }
    let fade = CATransition()
    fade.duration = 0.3
    layer.add(fade, forKey: "turning")
  }

  /// Where the drawing under the finger has the planet and its moon, if not where the planet turns.
  private var slung: LoadingPlanetView.Slung? { canvas.isHidden ? nil : canvas.drawing.slung?(canvas.reach) }

  /// UIKit calls this again whenever what it read has changed. What was lit when the pull ended stays so while the space
  /// closes.
  override func updateProperties() {
    super.updateProperties()
    if let part = share()?.part { planet.part = part }
  }

  /// Nothing is pulled any more, and nothing turns.
  func rest() {
    isHidden = true
    planet.isHidden = true
  }

  /// `space`: where the list's top is, and how far its first row stands below it. The rows hide what does not fit into
  /// it, but over a header image, which goes on under the first of them. `leaves`: the planet goes with the space.
  func place(in space: CGRect, reach: CGFloat, isOnPicture: Bool, leaves: Bool) {
    frame = space
    clipsToBounds = !isOnPicture
    let middle = CGPoint(x: space.width / 2, y: PullCanvas.middle(of: space.height))
    canvas.frame = CGRect(x: middle.x - 55, y: 0, width: 110, height: 96)
    canvas.show(reach: reach, open: space.height, isOnPicture: isOnPicture)
    planet.center = middle
    stars.center = CGPoint(x: middle.x, y: slung?.planet ?? middle.y.rounded())
    stars.show(open: space.height, isOnPicture: isOnPicture)
    planet.tintColor = isOnPicture ? .white : .appAccent
    planet.alpha = leaves ? min(space.height / ListPull.band, 1) : isOnPicture ? min(space.height / 34, 1) : 1
    shade.isHidden = !isOnPicture
    shade.frame = CGRect(x: middle.x - 90, y: middle.y - 60, width: 180, height: 120)
    shade.alpha = canvas.isHidden ? planet.alpha : min(reach, 1)
    if !canvas.isHidden { count(reach: reach, open: space.height) }
  }

  /// The drawing was found when it was seen to its end, the stars with the first of them.
  private func count(reach: CGFloat, open: CGFloat) {
    if reach >= 1, let surprise {
      farSide.saw(surprise)
      self.surprise = nil
    }
    if !stars.isHidden, PullStarsView.part(of: 0, open: open) == 1 { farSide.saw(.pullStars) }
  }
}

/// Draws the pull while the finger has it. On the main thread, as the list itself then is.
private final class PullCanvasView: UIView {
  var drawing = PullDrawing.orbit { didSet { setNeedsDisplay() } }
  private(set) var reach: CGFloat = 0
  private var open: CGFloat = 0
  private var isOnPicture = false

  init() {
    super.init(frame: .zero)
    isOpaque = false
    contentMode = .redraw
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(reach: CGFloat, open: CGFloat, isOnPicture: Bool) {
    guard !isHidden, (reach, open, isOnPicture) != (self.reach, self.open, self.isOnPicture) else { return }
    (self.reach, self.open, self.isOnPicture) = (reach, open, isOnPicture)
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    // Whole pixels for every cell: no lines between them wherever the finger is.
    context.setShouldAntialias(false)
    context.translateBy(x: bounds.midX, y: 0)
    let tint = isOnPicture ? UIColor.white : UIColor.appAccent.resolvedColor(with: traitCollection)
    drawing.draw(PullCanvas(context: context, open: open, tint: tint.cgColor, isOnPicture: isOnPicture), reach)
  }
}

/// A soft shadow behind the planet, so that it can be seen on any header image, a white one too.
private final class PullShadeView: UIView {
  override static var layerClass: AnyClass { CAGradientLayer.self }

  init() {
    super.init(frame: .zero)
    guard let gradient = layer as? CAGradientLayer else { return }
    gradient.type = .radial
    gradient.colors = [0.5, 0.45, 0.32, 0.16, 0.05, 0].map { UIColor.black.withAlphaComponent($0).cgColor }
    gradient.locations = [0, 0.25, 0.45, 0.65, 0.83, 1]
    gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
    gradient.endPoint = CGPoint(x: 1, y: 1)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
