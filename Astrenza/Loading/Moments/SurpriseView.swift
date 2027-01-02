import AstrenzaDesign
import QuartzCore
import SwiftUI
import UIKit

/// A small surprise in its place (docs/spec.md, "Small surprises"), drawn round the middle of the room it is given. It
/// takes no touch and says nothing.
struct Surprise: UIViewRepresentable {
  private let drawing: SurpriseDrawing
  private let surprise: AppSurprise?

  /// `counts`: what was found when it is seen here.
  init(_ drawing: SurpriseDrawing, counts surprise: AppSurprise? = nil) {
    (self.drawing, self.surprise) = (drawing, surprise)
  }

  func makeUIView(context: Context) -> SurpriseView { SurpriseView(drawing, counts: surprise) }

  func updateUIView(_ view: SurpriseView, context: Context) {}
}

/// What a surprise is made of.
struct SurpriseDrawing {
  /// Puts layers into `middle`, whose zero is the middle of the view, and lets them move, in the colours of `look`.
  let draw: @MainActor (_ middle: CALayer, _ look: UITraitCollection) -> Void
  /// Set while a picture of one moment is made, in seconds from the beginning.
  @MainActor private static var stillAt: Double?

  /// Puts its layers into `middle` as they are at `time`.
  @MainActor func drawStill(_ middle: CALayer, _ look: UITraitCollection, at time: Double) {
    Self.stillAt = time
    draw(middle, look)
    Self.stillAt = nil
  }

  /// Leads one of `layer`'s values through a moment as `value` says for each time, on whole steps as everything in a
  /// drawing of cells. After that the layer has its own value again.
  @MainActor static func play(
    _ layer: CALayer, _ path: String, lasting seconds: Double, _ value: (_ time: Double) -> Any
  ) {
    if let stillAt { return layer.setValue(value(stillAt), forKeyPath: path) }
    let count = Int((seconds * 60).rounded())
    let values = (0..<count).map { value(Double($0) / 60) }
    MovingView.once(layer, path, through: values, lasting: seconds, isStepped: true)
  }

  /// A layer with the first of `strip`'s pictures, the middle of them at `place`.
  @MainActor static func picture(_ strip: PlanetStrip, at place: CGPoint) -> CALayer {
    let layer = CALayer()
    layer.contents = strip.picture
    layer.contentsRect = strip.parts[0]
    layer.magnificationFilter = .nearest
    layer.minificationFilter = .nearest
    layer.bounds.size = strip.size
    layer.position = place
    return layer
  }

  /// A square moon.
  @MainActor static func moon(_ side: CGFloat, _ color: CGColor, at place: CGPoint = .zero) -> CAShapeLayer {
    let layer = CAShapeLayer()
    layer.path = LoadingPlanetView.round(side)
    layer.fillColor = color
    layer.position = place
    return layer
  }
}

/// Its layers are made when it comes into a window and are gone when it leaves it or is hidden: nothing half played is
/// left anywhere, and nothing runs that nobody sees (decision 0011). Where nothing moves to please there are none.
final class SurpriseView: MovingView {
  private let drawing: SurpriseDrawing
  private let surprise: AppSurprise?
  let middle = CALayer()

  init(_ drawing: SurpriseDrawing, counts surprise: AppSurprise? = nil) {
    (self.drawing, self.surprise) = (drawing, surprise)
    super.init(frame: .zero)
    layer.addSublayer(middle)
    registerForTraitChanges([UITraitUserInterfaceStyle.self, AccentTrait.self]) { (view: Self, _) in view.restart() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // On a whole pixel, or the edges of the cells would blur.
    let scale = max(traitCollection.displayScale, 1)
    middle.position = CGPoint(x: (bounds.midX * scale).rounded() / scale, y: (bounds.midY * scale).rounded() / scale)
    CATransaction.commit()
  }

  override func start(isStill: Bool) {
    if isStill { return }
    drawing.draw(middle, traitCollection)
    if let surprise { count(surprise, after: 0.1) }
  }

  override func stop() { middle.sublayers = nil }
}
