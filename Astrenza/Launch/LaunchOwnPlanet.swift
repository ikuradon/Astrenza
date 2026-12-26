import CoreGraphics
import Foundation
import Stellarid

/// The planet of an account as it turns, for the start that shows it. It is drawn once, after a start and off the main
/// actor, and kept among the caches: the start that shows it only reads it.
enum LaunchOwnPlanet {
  static let suffix = ".planet"

  /// `account`: its public key.
  static func file(of account: String, in folder: URL = LiveAccountBackend.defaultCaches) -> URL {
    folder.appending(path: account + suffix, directoryHint: .notDirectory)
  }

  /// Draws it unless it is there, for the starts after this one.
  @concurrent
  static func prepare(for account: String) async {
    guard draw(for: account) else { return }
    await MainActor.run { LaunchDiary.change(in: .standard) { $0.planet = account } }
  }

  /// Whether it is there now.
  @discardableResult
  static func draw(for account: String, in folder: URL = LiveAccountBackend.defaultCaches) -> Bool {
    let file = file(of: account, in: folder)
    if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return true }
    let turn = Stellarid.turn(of: account, faces: LaunchTurningPlanet.faces)
    let data = Data([UInt8(turn.faces), UInt8(turn.diameter), UInt8(turn.avatar)] + turn.sky + turn.pixels)
    guard let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return false }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (try? packed.write(to: file, options: .atomic)) != nil
  }

  /// Nil: it is not there any more, as iOS may empty the caches.
  static func stored(for account: String, in folder: URL = LiveAccountBackend.defaultCaches) -> LaunchTurningPlanet? {
    guard let packed = try? Data(contentsOf: file(of: account, in: folder)),
      let data = try? (packed as NSData).decompressed(using: .lzfse) as Data, data.count > 6
    else { return nil }
    let sky = data[3..<6].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    return LaunchTurningPlanet(
      pixels: Data(data.dropFirst(6)), faces: Int(data[0]), side: PlanetTurn.side, diameter: Int(data[1]),
      avatar: Int(data[2]), sky: LaunchColor(sky))
  }
}

extension LaunchTurningPlanet {
  /// Nil: the pixels are not those of so many faces.
  init?(pixels: Data, faces: Int, side: Int, diameter: Int, avatar: Int, sky: LaunchColor) {
    guard faces > 0, diameter > 0, avatar > 0, pixels.count == side * side * 4 * faces,
      let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: pixels as CFData),
      let strip = CGImage(
        width: side, height: side * faces, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
        decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)
    else { return nil }
    self.init(strip: strip, faces: faces, side: side, diameter: diameter, avatar: avatar, sky: sky)
  }
}
