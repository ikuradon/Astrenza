import CoreGraphics
import QuartzCore
import Testing
import UIKit

@testable import Astrenza

/// What the starts draw: nothing may flash where they take over from iOS and where they give way to Home.
@MainActor
struct LaunchDrawingTests {
  private nonisolated static let sizes = [
    CGSize(width: 402, height: 874), CGSize(width: 874, height: 402), CGSize(width: 1_376, height: 1_032),
    CGSize(width: 320, height: 1_032),
  ]

  private func colors(isDark: Bool) -> LaunchColors {
    LaunchColors(UITraitCollection(userInterfaceStyle: isDark ? .dark : .light), tint: .systemIndigo)
  }

  /// A stage that stands still at `time`. `wrote`: how large each text on it is, in the stage's own points.
  private func stage(
    _ size: CGSize, at time: Double, isDark: Bool = false, wrote: @escaping (Double) -> Void = { _ in }
  ) -> LaunchStage {
    let traits = UITraitCollection(displayScale: 1)
    let stage = LaunchStage(colors: colors(isDark: isDark), stillAt: time) {
      wrote($1)
      return LaunchType($0, $1, $2, $3, $4, traits)
    }
    stage.fill(size)
    return stage
  }

  /// `render(in:)` draws a layer without any size as if it had one.
  private func hideWhatHasNoSize(_ layer: CALayer) {
    if layer.transform.m11 == 0 { layer.isHidden = true }
    for part in layer.sublayers ?? [] { hideWhatHasNoSize(part) }
  }

  /// The colours of the pixels over a ground nothing else has.
  private func colors(of layer: CALayer, _ size: CGSize) throws -> Set<UInt32> {
    let (wide, high) = (Int(size.width), Int(size.height))
    var pixels = [UInt32](repeating: 0, count: wide * high)
    try pixels.withUnsafeMutableBytes { bytes in
      let context = try #require(
        CGContext(
          data: bytes.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
      let screen = CALayer()
      screen.bounds.size = size
      screen.addSublayer(layer)
      hideWhatHasNoSize(layer)
      screen.render(in: context)
    }
    return Set(pixels)
  }

  private static let ground = UInt32(0xFF00_FF00)

  private var plan: LaunchPlan {
    LaunchPlan(show: .start(.light), stands: 0.8, intro: 0.59, date: Date(timeIntervalSince1970: 1_798_000_000))
  }

  private func own() throws -> LaunchTurningPlanet {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let account = String(repeating: "0d", count: 32)
    #expect(LaunchOwnPlanet.stored(for: account, in: folder) == nil)
    #expect(LaunchOwnPlanet.draw(for: account, in: folder))
    return try #require(LaunchOwnPlanet.stored(for: account, in: folder))
  }

  @Test(arguments: LaunchShow.all, sizes) func theFirstFrameIsThePlainBackground(_ show: LaunchShow, _ size: CGSize)
    throws
  {
    for isDark in [false, true] {
      let stage = stage(size, at: 0, isDark: isDark)
      switch show {
      case .start(let start): _ = start.parts(on: stage, intro: 0.59, face: 3, .stripedPlanet, hasRiceCake: true)
      case .joke(.own): _ = OwnPlanetJoke(stage, own: try own())
      case .joke(let joke): _ = try #require(joke.drawing(on: stage, plan))
      }
      #expect(try colors(of: stage.layer, size) == [isDark ? 0xFF00_0000 : 0xFFFF_FFFF])
    }
  }

  /// The light of the race was at the moon before the cover came.
  @Test func theRaceAfterASlowStartBeginsPlain() throws {
    let stage = stage(Self.sizes[0], at: 0)
    _ = RaceJoke(stage, ahead: 3, least: 0.8, face: 3, round: 1)
    #expect(try colors(of: stage.layer, Self.sizes[0]) == [0xFFFF_FFFF])
  }

  @Test(arguments: LaunchOpening.allCases, sizes) func anOpeningLeavesNothing(_ opening: LaunchOpening, _ size: CGSize)
    throws
  {
    for (start, hasRiceCake) in LaunchStart.allCases.flatMap({ [($0, false), ($0, true)] }) {
      let stage = stage(size, at: 0.8 + opening.seconds)
      let parts = start.parts(on: stage, intro: 0.59, face: 3, .ringedLetter, hasRiceCake: hasRiceCake)
      opening.open(
        stage, parts, LaunchStage.Stretch(start: 0.8, length: opening.seconds),
        pill: CGRect(x: stage.screen.maxX - 70, y: stage.screen.minY + 110, width: 58, height: 30))
      #expect(try colors(of: stage.layer, size) == [Self.ground], "\(start) \(hasRiceCake)")
    }
  }

  /// All of it is there while the start stands: the leaf of the orange is its highest part.
  @Test(arguments: [LaunchStart.light, .stars, .moon], sizes)
  func theRiceCakeLiesOnThePlanet(_ start: LaunchStart, _ size: CGSize) throws {
    let leaf = UInt32(0xFFB8_BD4F)
    for isThere in [true, false] {
      let stage = stage(size, at: 0.8)
      _ = start.parts(on: stage, intro: 0.59, face: 3, .pixelPlanet, hasRiceCake: isThere)
      #expect(try colors(of: stage.layer, size).contains(leaf) == isThere)
    }
  }

  /// The night of 24 December 2026 has a full moon, the one of the 17th a half one.
  @Test(arguments: [("2026-12-24T12:00:00Z", true), ("2026-12-17T12:00:00Z", false)])
  func theFullMoonHasItsHare(_ evening: String, _ isFull: Bool) throws {
    // In the accent's lightest tone.
    let tone = colors(isDark: false).tint.mixed(0.9).hex
    let hare = UInt32(0xFF00_0000) | (tone & 0xFF) << 16 | tone & 0xFF00 | tone >> 16
    let moon = SkyMoon(on: try Date(evening, strategy: .iso8601), in: .gmt)
    #expect((moon.name == .full) == isFull)
    let stage = stage(Self.sizes[0], at: 1)
    _ = TonightJoke(stage, moon: moon)
    #expect(try colors(of: stage.layer, Self.sizes[0]).contains(hare) == isFull, "\(String(tone, radix: 16))")
  }

  @Test(arguments: LaunchJoke.allCases, sizes) func aJokeLeavesNothing(_ joke: LaunchJoke, _ size: CGSize) throws {
    let stage = stage(size, at: joke.seconds + joke.leaves)
    let stretch = LaunchStage.Stretch(start: joke.seconds, length: joke.leaves)
    guard joke != .own else {
      // That one stays: it lies on the account's picture, and nowhere else.
      let picture = CGRect(x: 16, y: 60, width: 32, height: 32)
      OwnPlanetJoke(stage, own: try own()).leave(stretch, to: stage.layer.convert(picture, from: nil))
      return
    }
    let drawing = try #require(joke.drawing(on: stage, plan))
    drawing.homeStands(at: 0.3, after: 0.23)
    drawing.leave(stretch)
    #expect(try colors(of: stage.layer, size) == [Self.ground])
  }

  @Test(arguments: LaunchJoke.allCases, sizes) func everyTextCanBeRead(_ joke: LaunchJoke, _ size: CGSize) throws {
    var smallest = Double.infinity
    let stage = stage(size, at: joke.seconds) { smallest = min(smallest, $0) }
    let drawing: any LaunchDrawing =
      joke == .own ? OwnPlanetJoke(stage, own: try own()) : try #require(joke.drawing(on: stage, plan))
    drawing.homeStands(at: 0.3, after: 0.23)
    _ = stage.text("Opening your posts", 16, at: drawing.waiting)
    #expect(smallest * Double(stage.layer.affineTransform().a) >= 10.999)
  }

  /// The race is drawn once more when the phone turns, 0.65 seconds after the first frame. Its number goes on.
  @Test func theRaceCountsNoSecondTwice() throws {
    let (told, opened, now) = (LaunchClock.told, LaunchClock.opened, CACurrentMediaTime())
    defer { (LaunchClock.told, LaunchClock.opened) = (told, opened) }
    (LaunchClock.told, LaunchClock.opened) = (nil, now - 0.755)
    let stage = stage(CGSize(width: 874, height: 402), at: 0.65)
    stage.began = now - 0.65
    _ = try #require(LaunchJoke.race.drawing(on: stage, plan))
    let digits = try #require(stage.words.sublayers?.prefix(4)).map { Int(($0.contentsRect.minY * 10).rounded()) }
    // Hundredths, rounded up as in every number of a start; the second place is the point's.
    let number = digits[0] * 100 + digits[2] * 10 + digits[3]
    #expect(number == 76)
  }
}
