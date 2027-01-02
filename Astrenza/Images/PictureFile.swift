import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture to be kept, as its site has it: its bytes, what they are, and a name.
struct PictureFile: Hashable, Sendable {
  let bytes: Data
  let type: UTType
  /// Without what a file's name ends with.
  let name: String

  /// Nil: the bytes are no picture.
  init?(_ bytes: Data, from address: String) {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) > 0,
      let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .image)
    else { return nil }
    (self.bytes, self.type, name) = (bytes, type, Self.name(in: address))
  }

  var fileName: String { type.preferredFilenameExtension.map { "\(name).\($0)" } ?? name }

  /// The last part of the address, which anybody can write: only what may stand in a file's name.
  private static func name(in address: String) -> String {
    let last = URL(string: address)?.deletingPathExtension().lastPathComponent ?? ""
    let name = last.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(60)
    return name.isEmpty ? "picture" : String(name)
  }

  private static let folder = FileManager.default.temporaryDirectory.appending(
    path: "KeptPictures", directoryHint: .isDirectory)

  /// As a file, for what takes one. The one before it goes: nothing waits for it any more.
  @concurrent
  func written() async -> URL? {
    try? FileManager.default.removeItem(at: Self.folder)
    let folder = Self.folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let file = folder.appending(path: fileName, directoryHint: .notDirectory)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try bytes.write(to: file)
      return file
    } catch {
      return nil
    }
  }
}
