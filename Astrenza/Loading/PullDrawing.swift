import CoreGraphics
import Foundation
import UIKit

/// One of the ways a pull is drawn (docs/spec.md, "A pull"; decision 0011): a picture of how far the finger is and of
/// nothing else, so it follows both ways and at any speed. It decides nothing. From the threshold on it shows the
/// planet's first face and the moon at the left of its orbit, where the turning planet begins that takes its place when
/// the finger is lifted (`LoadingPlanetView.takeOver(from:)`).
@MainActor
struct PullDrawing {
  let name: String
  /// Draws a pull that is `reach` of the way to the threshold, 1 being there.
  let draw: (_ canvas: PullCanvas, _ reach: CGFloat) -> Void
  /// Where it leaves the planet and the moon, from the top of the space, if not where the planet turns.
  var slung: ((_ reach: CGFloat) -> LoadingPlanetView.Slung)?

  /// One of them is picked for each pull.
  static let all = [orbit, sunrise, cells, sling]

  /// With "Reduce Motion": the planet stands on its orbit and grows brighter.
  static let calm = PullDrawing(name: "calm") { canvas, reach in
    canvas.faded(min(reach, 1)).system(at: canvas.middle, turn: 3 / 8)
  }

  /// The planet rolls with the finger, once round up to the threshold. Its orbit is drawn dot by dot, the moon at the
  /// head of the line, and closes there.
  static let orbit = PullDrawing(name: "orbit") { canvas, reach in
    let canvas = canvas.faded(min(reach / 0.25, 1))
    if reach >= 1 { return canvas.closed(at: canvas.middle) }
    canvas.system(
      at: canvas.middle, face: Int(reach * CGFloat(TurningPlanet.faces)), turn: reach, dots: reach, light: 0.6)
  }

  /// The planet rises from behind the first row, and its orbit and moon come out when it is up.
  static let sunrise = PullDrawing(name: "sunrise") { canvas, reach in
    // In a profile no row hides it: the header image goes on there.
    let canvas = canvas.faded(canvas.isOnPicture ? min(reach / 0.5, 1) : 1)
    if reach >= 1 { return canvas.closed(at: canvas.middle) }
    let below = canvas.open + 19
    let height = below + (canvas.middle - below) * reach
    // It turns to the first face.
    let face = TurningPlanet.faces + Int(((reach - 1) * 12).rounded(.down))
    canvas.system(at: height, face: face, turn: nil, light: 0.6 * max((reach - 0.85) / 0.15, 0))
  }

  /// The planet's cells fall into their places, from its lowest row up. When it is whole, the moon is there.
  static let cells = PullDrawing(name: "cells") { canvas, reach in
    if reach >= 1 { return canvas.closed(at: canvas.middle) }
    let side = TurningPlanet.side
    for cell in TurningPlanet.cells[0] {
      let jitter = CGFloat((cell.column * 37 + cell.line * 91) % 17) / 17
      let turn = CGFloat(side - 1 - cell.line) / CGFloat(side) * 0.72 + jitter * 0.1
      let left = pow(1 - min(max((reach - turn) / 0.18, 0), 1), 3)
      guard left < 1 else { continue }
      let place = CGPoint(x: ((jitter - 0.5) * 34 * left).rounded(), y: canvas.middle - (30 * left).rounded())
      canvas.faded(1 - left).fill(cell, ofPlanetAt: place)
    }
  }

  /// The moon is drawn down from the planet like a stone in a sling. Let go, it flies onto its orbit.
  static let sling = PullDrawing(name: "sling") { canvas, reach in
    let place = slungPlace(reach)
    let canvas = canvas.faded(min(reach / 0.2, 1))
    let band = canvas.faded(reach >= 1 ? 1 : 0.55)
    let from = place.planet + 2
    for step in 0..<7 {
      let way = CGFloat(step) / 7
      let height = (from + (place.moon - from) * way).rounded()
      for side in [CGFloat(-1), 1] { band.dot(at: CGPoint(x: (side * 17 * (1 - way)).rounded(), y: height)) }
    }
    canvas.planet(at: place.planet, face: 0)
    canvas.moon(at: CGPoint(x: 0, y: place.moon), side: reach >= 1 ? 9 : 7)
  } slung: { reach in
    slungPlace(reach)
  }

  /// Drawn as far as it goes it sinks a little with the space, and there is room for the stars above it.
  private static func slungPlace(_ reach: CGFloat) -> LoadingPlanetView.Slung {
    let sunk = min(max(reach - 1.15, 0) * 40, 8).rounded()
    return LoadingPlanetView.Slung(planet: 24 + sunk, moon: 30 + 46 * min(reach, 1.15) + sunk)
  }

  // MARK: - Which one

  private static var last: String?

  /// The drawing of a pull that begins: the one that was chosen, or each as likely as the others, but not the one of the
  /// pull before. Without surprises the planet always rolls.
  static func next(_ farSide: FarSide = .shared) -> PullDrawing {
    #if DEBUG
      let named = UserDefaults.standard.string(forKey: "AstrenzaPullDrawing")
      if let drawing = (all + [calm]).first(where: { $0.name == named }) { return drawing }
    #endif
    if Stillness.isOn { return calm }
    if case .only(let drawing?) = farSide.choice(at: .pull, among: all, name: \.name) { return drawing }
    if !farSide.hasSurprises { return orbit }
    let drawing = all.filter { $0.name != last }.randomElement() ?? orbit
    last = drawing.name
    return drawing
  }
}

/// The space a pull opened, and the parts of the planet to draw into it. Points are from the middle of its upper edge.
@MainActor
struct PullCanvas {
  let context: CGContext
  /// How high the space is.
  let open: CGFloat
  let tint: CGColor
  let isOnPicture: Bool
  private(set) var shown: CGFloat = 1

  private static let cell = LoadingPlanet.Size.regular.cell
  private static let path = LoadingPlanet.Size.regular.orbit

  /// Where the planet turns: the middle of the space, unless the finger drew it far beyond the threshold.
  static func middle(of open: CGFloat) -> CGFloat { min(open / 2, 60) }
  var middle: CGFloat { Self.middle(of: open) }

  func faded(_ part: CGFloat) -> PullCanvas {
    var canvas = self
    canvas.shown *= part
    return canvas
  }

  /// The planet with its orbit whole and lit up: lifted now, the list refreshes.
  func closed(at height: CGFloat) { system(at: height, turn: 0, light: 1, moon: 8) }

  /// The planet and its orbit, what lies behind it first. `turn`: how far round the moon is, nil without one; `dots`:
  /// how much of the orbit is there.
  func system(
    at height: CGFloat, face: Int = 0, turn: CGFloat?, dots: CGFloat = 1,
    light: CGFloat = CGFloat(PlanetScene.light), moon side: CGFloat = 6
  ) {
    let orbit = Self.path
    let places = (0..<Int(dots * CGFloat(orbit.dots) + 0.001)).map { orbit.place($0, of: orbit.dots) }
    let moonPlace = turn.map(orbit.place)
    let line = faded(light)
    for isBehind in [true, false] {
      if !isBehind { planet(at: height, face: face) }
      for place in places where place.isBehind == isBehind {
        line.dot(at: CGPoint(x: place.point.x, y: height + place.point.y))
      }
      if let moonPlace, moonPlace.isBehind == isBehind {
        moon(at: CGPoint(x: moonPlace.point.x, y: height + moonPlace.point.y), side: side)
      }
    }
  }

  func planet(at height: CGFloat, face: Int) {
    for cell in TurningPlanet.cells[face] { fill(cell, ofPlanetAt: CGPoint(x: 0, y: height)) }
  }

  func fill(_ cell: TurningPlanet.Cell, ofPlanetAt middle: CGPoint) {
    let half = CGFloat(TurningPlanet.side) / 2
    fill(
      CGRect(
        x: middle.x + (CGFloat(cell.column) - half) * Self.cell, y: middle.y + (CGFloat(cell.line) - half) * Self.cell,
        width: Self.cell, height: Self.cell),
      cell.color)
  }

  func dot(at middle: CGPoint) {
    let half = Self.path.dot / 2
    fill(CGRect(x: middle.x - half, y: middle.y - half, width: half * 2, height: half * 2), tint)
  }

  func moon(at middle: CGPoint, side: CGFloat) {
    context.setAlpha(shown)
    context.setFillColor(tint)
    context.saveGState()
    context.translateBy(x: middle.x, y: middle.y)
    context.addPath(LoadingPlanetView.round(side))
    context.fillPath()
    context.restoreGState()
  }

  private func fill(_ rect: CGRect, _ color: CGColor) {
    context.setAlpha(shown)
    context.setFillColor(color)
    context.fill(rect)
  }
}
