import QuartzCore
import SwiftUI
import UIKit

/// A list has nothing older: a flag under the words of its last row, which is as high without it. Home has blank room
/// there (`TimelineLayoutPolicy.endRowRoom`). Elsewhere it stands on the row's line for a reason, as this end has none, and
/// the ground goes down to the row's edge.
struct EndFlag: View {
  let hasRoomBelow: Bool

  private static let size = CGSize(width: 104, height: 48)
  /// What there is of it on the line for a reason: that line and the row's margin below it.
  private static let (line, margin): (CGFloat, CGFloat) = (24, 12)

  @ViewBuilder var body: some View {
    if FarSide.shared.hasSurprises { flag }
  }

  private var flag: some View {
    Surprise(.flag, counts: .flag)
      .frame(width: Self.size.width, height: Self.size.height)
      .frame(height: hasRoomBelow ? nil : Self.line + Self.margin, alignment: .top)
      .clipped()
      // In Home near the words above it: the button that opens the composer, and a banner, lie over the lower part.
      .padding(.bottom, hasRoomBelow ? TimelineLayoutPolicy.endRowRoom - Self.size.height - 14 : -Self.margin)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// The sign of the Messages tab while there is none: an envelope in a ring, or the system's where nothing moves to
/// please (`Stillness`) and without surprises.
struct NoMessagesSign: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if reduceMotion || LowPower.shared.isOn || !FarSide.shared.hasSurprises {
      Image(systemName: "envelope")
    } else {
      Surprise(.envelope, counts: .envelope).frame(width: 84, height: 48)
    }
  }
}

/// What stands in the places where nothing else is.
extension SurpriseDrawing {

  /// Nothing older: a flag waves on the ground of a planet seen from close by, and the moon sits beside it.
  static let flag = SurpriseDrawing { middle, look in
    let color = PlanetTint(look).color
    let flag = PlanetStrip(columns: 7, rows: 9, cell: 2, steps: 2, seconds: 1.8) { step, cells in
      for (line, row) in flagRows[step].enumerated() {
        for (column, sign) in row.enumerated() where sign == "m" { cells.set(column, line, color) }
      }
    }
    let waving = picture(flag, at: CGPoint(x: 15, y: -11))
    MovingView.turn(waving, through: ["contentsRect": flag.parts], lasting: flag.seconds)
    let stars = CAShapeLayer()
    let path = CGMutablePath()
    for place in [CGPoint(x: -36, y: -18), CGPoint(x: 40, y: -12)] {
      path.addRect(CGRect(origin: place, size: CGSize(width: 2, height: 2)))
    }
    (stars.path, stars.fillColor, stars.opacity) = (path, color.cgColor, 0.45)
    let moon = moon(6, color.cgColor, at: CGPoint(x: -14, y: -5))
    for layer in [picture(ground, at: CGPoint(x: 0, y: 11)), waving, moon, stars] { middle.addSublayer(layer) }
  }

  private static let flagRows = [
    ["m......", "mmm....", "mmmmmm.", "mmmmmm.", "m..mmm.", "m......", "m......", "m......", "m......"],
    ["m......", "m..mm..", "mmmmmm.", "mmmmmm.", "mmm....", "m......", "m......", "m......", "m......"],
  ]

  /// The horizon; it dissolves at its ends and below.
  private static let ground = PlanetStrip(columns: 52, rows: 13, cell: 2, steps: 1, seconds: 1) { _, cells in
    for column in 0..<52 {
      let across = Double(column) - 26
      let top = Int((pow(across + 0.5, 2) / 130).rounded())
      for row in top..<13 {
        let gone = max(Double(row - 8) / 4.4, (abs(across + 0.5) - 18) / 8)
        guard gone <= LaunchGrain.coarse(column + 2, row) else { continue }
        let depth = Double(row - top)
        let band = (depth + (across + 30) * 0.22).truncatingRemainder(dividingBy: 7)
        let ground: TurningPlanet.Ground = band < 2.4 ? .band : band < 5.6 ? .sand : .cloud
        cells.set(column, row, LaunchColor(depth + across * 0.5 > 9 ? ground.shade : ground.color))
      }
    }
  }

  /// No messages yet: an envelope in the colours of the app's planet floats in its ring.
  static let envelope = SurpriseDrawing { middle, look in
    let color = PlanetTint(look).color
    for isFront in [false, true] {
      let ring = picture(ring(color, isFront: isFront), at: .zero)
      (ring.opacity, ring.zPosition) = (isFront ? 1 : 0.55, isFront ? 2 : 0)
      middle.addSublayer(ring)
    }
    let letter = picture(letter, at: .zero)
    letter.zPosition = 1
    let heights = [0, -2, -2, 0, 0, 2, 2, 0]
    MovingView.turn(letter, through: ["position.y": heights], lasting: 4)
    middle.addSublayer(letter)
  }

  /// Seen from behind, with its flap.
  private static let letter = PlanetStrip(columns: 23, rows: 15, cell: 2, steps: 1, seconds: 1) { _, cells in
    for row in 0..<15 {
      for column in 0..<23 {
        let flap = 9.2 - Double(abs(column - 11)) * 0.82
        let ground: TurningPlanet.Ground =
          Double(row) < flap - 0.8 ? .cloud : Double(row) < flap + 0.3 ? .band : .sand
        let isShaded = Double(column) + Double(row) * 1.7 > 29
        cells.set(column, row, LaunchColor(isShaded ? ground.shade : ground.color))
      }
    }
  }

  /// Half of a ring, before the envelope or behind it.
  private static func ring(_ color: LaunchColor, isFront: Bool) -> PlanetStrip {
    PlanetStrip(columns: 42, rows: 24, cell: 2, steps: 1, seconds: 1) { _, cells in
      let tilt = -16 * Double.pi / 180
      for row in 0..<24 {
        for column in 0..<42 {
          let (x, y) = (Double(column) - 20.5, Double(row) - 11.5)
          let (across, down) = (x * cos(tilt) + y * sin(tilt), y * cos(tilt) - x * sin(tilt))
          let isInside = pow(across / 16.2, 2) + pow(down / 3.6, 2) <= 1
          guard pow(across / 19, 2) + pow(down / 5.4, 2) <= 1, !isInside, (down >= 0) == isFront else { continue }
          cells.set(column, row, color)
        }
      }
    }
  }
}
