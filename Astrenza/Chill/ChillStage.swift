import CoreGraphics
import Foundation

/// What the painter is asked for: everything about one picture that is not the scene's own.
struct ChillLook: Sendable {
  /// Nothing goes on: "Reduce Motion", Low Power Mode.
  var isStill = false
  var time: String?
  var band: ChillBand?
  /// 0 to 1: how far it has grown dimmer.
  var dark = 0.0
  /// 0 to 1: how much of it is there while it comes and goes, cell by cell.
  var open = 1.0
}

struct ChillPicture: Sendable {
  let image: CGImage
  /// The surprise is to be seen in it, at its best.
  var found: AppSurprise?
}

/// A scene with its surprise, which comes now and then. Pure: a frame is a number, and chance has a seed.
struct ChillStage {
  let kind: ChillKind
  private let often: HowOften
  private let cells = ChillCells()
  private var scene: any ChillScene
  private var dice: ChillDice
  private var frame: Int
  /// The frame its surprise began at, or the one the next begins at; nil: none comes.
  private var began: Int?
  private var next: Int?

  /// The first one comes after 45 to 75 seconds, the others 90 to 180 after the one before.
  private static let first = 450.0
  private static let later = 900.0

  init(_ kind: ChillKind, seed: UInt32, often: HowOften) {
    (self.kind, self.often) = (kind, often)
    dice = ChillDice(seed: seed)
    scene = kind.make(ChillDice(seed: seed ^ 0x5EED))
    frame = 0
    // It has been going on for a while.
    while frame < kind.start {
      scene.step(frame, nil)
      frame += 1
    }
    next = pause(Self.first, 300)
  }

  private mutating func pause(_ least: Double, _ more: Double) -> Int? {
    let frames = dice.roll(least, more)
    let factor: Double? =
      switch often {
      case .never: nil
      case .seldom: 4
      case .asMeant: 1
      case .often: 0.5
      case .always: 0.1
      }
    return factor.map { frame + Int(frames * $0) }
  }

  /// The next picture. Nil only without memory.
  mutating func paint(_ look: ChillLook) -> ChillPicture? {
    if !look.isStill { step() }
    let surprise = look.isStill ? nil : began.map { frame - $0 }
    scene.draw(on: cells, frame, surprise)
    if let time = look.time { scene.drawClock(time, on: cells) }
    look.band?.draw(on: cells, kind.band)
    guard let image = cells.image(kind.colors, dark: look.dark, open: look.open) else { return nil }
    return ChillPicture(image: image, found: surprise == kind.lasts / 2 ? kind.surprise : nil)
  }

  private mutating func step() {
    frame += 1
    if let started = began, frame - started > kind.lasts {
      began = nil
      next = pause(Self.later, Self.later)
    }
    if began == nil, let due = next, frame >= due { (began, next) = (frame, nil) }
    scene.step(frame, began.map { frame - $0 })
  }

  /// A piece of a scene for the page that leads to it.
  static func little(_ kind: ChillKind) -> CGImage? {
    var stage = ChillStage(kind, seed: 7, often: .never)
    guard let whole = stage.paint(ChillLook()) else { return nil }
    let (width, height) = (littleSize.width, littleSize.height)
    return whole.image.cropping(
      to: CGRect(x: kind.middle.x - width / 2, y: kind.middle.y - height / 2, width: width, height: height))
  }

  /// In cells.
  static let littleSize = (width: 60, height: 44)
}

/// Draws off the main actor: a picture takes a third of a millisecond, the first one of a scene some more.
actor ChillPainter {
  private let kind: ChillKind
  private let often: HowOften
  private var stage: ChillStage?

  init(_ kind: ChillKind, often: HowOften) { (self.kind, self.often) = (kind, often) }

  func paint(_ look: ChillLook) -> ChillPicture? {
    var stage = stage ?? ChillStage(kind, seed: .random(in: .min ... .max), often: often)
    // One owner at a time, so nothing is copied.
    self.stage = nil
    defer { self.stage = stage }
    return stage.paint(look)
  }
}

/// A dark strip of its own over a scene, so that what stands on it is easy to read.
struct ChillBand: Equatable, Sendable {
  /// As wide as the picture but for four columns on either side.
  static let width = 90
  static let side = 4
  static let least = 20

  var left = side
  let top: Int
  let rows: Int
  /// Whose words they are, as a number: a small planet stands for them. Nil: nobody's.
  var writer: Int?

  func draw(on cells: ChillCells, _ look: ChillKind.Band) {
    cells.rect(left + 1, top, Self.width - 2, rows, look.edge)
    cells.rect(left, top + 1, Self.width, rows - 2, look.edge)
    cells.rect(left + 1, top + 1, Self.width - 2, rows - 2, 0)
    guard let writer else { return }
    let colors = look.planets[writer % look.planets.count]
    let middle = Double(top) + Double(rows - 1) / 2
    cells.oval(Double(left + 10), middle, 6.4, 6.4) { spot in
      let ground = ChillGrain.clouds(
        spot.across * 1.4 + Double(writer * 13), spot.down * 2.2 + spot.across * 0.8 + 5, 3)
      if spot.across + spot.down > 0.72 { return look.edge }
      return colors[ground < 0.42 ? 0 : ground < 0.6 ? 1 : 2]
    }
  }
}

extension ChillCells {
  /// The cells in their colours, a pixel for each. `dark`: after ten minutes the darks go, and the lights stay a little.
  /// `open`: how much of it is there, in blocks of two by two.
  func image(_ colors: [UInt32], dark: Double = 0, open: Double = 1) -> CGImage? {
    let inks = colors.map { Self.ink($0, dark) }
    var pixels = [UInt32](repeating: 0, count: Self.count)
    for index in 0..<Self.count where inks.indices.contains(Int(cells[index])) {
      pixels[index] = inks[Int(cells[index])]
    }
    if open < 1 {
      for index in 0..<Self.count {
        let (y, x) = index.quotientAndRemainder(dividingBy: Self.columns)
        if ChillGrain.hash(x >> 1, y >> 1, 3) >= open { pixels[index] = 0 }
      }
    }
    let data = pixels.withUnsafeBytes { Data($0) }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: data as CFData)
    else { return nil }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
    return CGImage(
      width: Self.columns, height: Self.rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.columns * 4,
      space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false,
      intent: .defaultIntent)
  }

  private static func ink(_ color: UInt32, _ dark: Double) -> UInt32 {
    let parts = [16, 8, 0].map { Double(color >> $0 & 0xFF) }
    let light = (parts[0] * 0.3 + parts[1] * 0.59 + parts[2] * 0.11) / 255
    let kept = dark.mix(1, 0.2 + 0.32 * light)
    // It grows warmer, too.
    let warm = [1, dark.mix(1, 0.95), dark.mix(1, 0.86)]
    return zip(parts, warm).reduce(0xFF) { $0 << 8 | UInt32($1.0 * kept * $1.1) }
  }
}
