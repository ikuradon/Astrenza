import Foundation

/// A planet from all sides: its faces on a whole turn, one below the other. RGBA, eight bits each, clear around the
/// planet and its rim of sky.
public struct PlanetTurn: Equatable, Sendable {
  /// How wide and high each face is, in pixels.
  public static let side = 72
  public let faces: Int
  /// The planet's own width, in pixels.
  public let diameter: Int
  /// How many of the pixels around its middle its avatar shows (`Stellarid.avatar`).
  public let avatar: Int
  /// The sky around it: red, green and blue.
  public let sky: [UInt8]
  public let pixels: [UInt8]
}

extension Stellarid {
  /// The planet of `text`, turning to the right. The first face is the one its picture shows, without what goes round
  /// it.
  public static func turn(of text: String, faces: Int) -> PlanetTurn {
    let scene = Scene(text)
    let balls = scene.planets.map(\.map)
    let rim = PixelDisc(diameter: scene.size + 8)
    var pixels = [UInt8](repeating: 0, count: PlanetTurn.side * PlanetTurn.side * 4 * faces)
    for face in 0..<faces {
      /// Colours a pixel, counted from the middle.
      func set(_ x: Double, _ y: Double, _ color: Color?) {
        let half = Double(PlanetTurn.side / 2)
        let (column, row) = (Int((x + half).rounded(.down)), Int((y + half).rounded(.down)))
        guard let color, 0..<PlanetTurn.side ~= column, 0..<PlanetTurn.side ~= row else { return }
        let index = ((face * PlanetTurn.side + row) * PlanetTurn.side + column) * 4
        (pixels[index], pixels[index + 1], pixels[index + 2]) = (color.red, color.green, color.blue)
        pixels[index + 3] = 255
      }
      for (row, width) in rim.rows.enumerated() {
        for column in 0..<width {
          set(
            Double(column) - Double(width) / 2 + 0.5, Double(row) - Double(rim.rows.count) / 2,
            scene.palette.background)
        }
      }
      let turned = Double(face) / Double(faces) * 2
      for ball in balls.reversed() { ball.drawBack(turned, set) }
      for ball in balls { ball.drawFront(turned, set) }
    }
    let sky = scene.palette.background
    return PlanetTurn(
      faces: faces, diameter: scene.size, avatar: scene.avatar, sky: [sky.red, sky.green, sky.blue], pixels: pixels)
  }
}

/// The colours of a planet's whole surface, or of its clouds: worked out once for all of its faces.
private struct PlanetMap {
  let planet: Planet
  /// Twice as wide as high: the near side, then the far one.
  let rows: [[Color?]]

  /// `turned`: by how many widths of the planet.
  func drawFront(_ turned: Double, _ set: (Double, Double, Color?) -> Void) {
    draw(turned, 1, from: 0, set) { $0 }
  }

  func drawBack(_ turned: Double, _ set: (Double, Double, Color?) -> Void) {
    guard let color = planet.backColor else { return }
    draw(turned, -1, from: 1, set) { $0 == nil ? nil : color }
  }

  private func draw(
    _ turned: Double, _ direction: Double, from side: Double, _ set: (Double, Double, Color?) -> Void,
    _ shown: (Color?) -> Color?
  ) {
    let diameter = planet.diameter
    let away = Int((turned * Double(diameter)).rounded())
    for (row, width) in PixelDisc(diameter: diameter).rows.enumerated() {
      for column in 0..<width {
        let along = Int(((Double(column) / Double(width) + side) * Double(diameter)).rounded(.down)) - away
        set(
          direction * (Double(column) - Double(width) / 2 + 0.5), Double(row) - Double(diameter) / 2,
          shown(rows[row][(along % (diameter * 2) + diameter * 2) % (diameter * 2)]))
      }
    }
  }
}

extension Planet {
  fileprivate var map: PlanetMap {
    PlanetMap(
      planet: self,
      rows: (0..<diameter).map { row in (0..<(diameter * 2)).map { color(Double($0), Double(row)) } })
  }
}
