import Compose
import Foundation
import NostrKit
import Store

/// A picture in the composer: a file on this device, and once it was uploaded where it is.
public struct DraftPicture: Codable, Hashable, Identifiable, Sendable {
  /// Of its file, in lowercase hex; it also names the file.
  public let sha256: String
  public let mediaType: String
  public let width: Int
  public let height: Int
  /// `PreparedPicture.blurhash`; nil: a draft from before the app made one.
  public let blurhash: String?
  /// What it shows, for people who cannot see it.
  public var alt = ""
  /// Where it is since it was uploaded: it is not uploaded to this server again.
  public private(set) var upload: Upload?

  public struct Upload: Codable, Hashable, Sendable {
    /// `PictureServer.name`.
    public let server: String
    public let url: String
  }

  public var id: String { sha256 }

  public init(_ picture: PreparedPicture) {
    (sha256, mediaType, width, height) = (picture.sha256, picture.mediaType, picture.width, picture.height)
    blurhash = picture.blurhash
  }

  /// Its address on this server; nil: it was not uploaded there.
  public func address(on server: PictureServer) -> String? { upload?.server == server.name ? upload?.url : nil }

  public mutating func setUploaded(at url: String, on server: PictureServer) {
    upload = Upload(server: server.name, url: url)
  }

  /// Its address if that names the file. One that does not can be anybody's picture: the server said it, nobody checked.
  public var namedAddress: String? {
    upload.flatMap { PictureUploader.hash(in: $0.url) == sha256 ? $0.url : nil }
  }

  public func uploaded(at url: String) -> UploadedPicture {
    UploadedPicture(
      url: url, mediaType: mediaType, sha256: sha256, width: width, height: height, blurhash: blurhash, alt: alt)
  }
}

/// The pictures of one account's drafts on the disk: a directory for each place with the files and a list of them. The
/// app keeps it beside the account's store, out of backups. It is never made here: when the account was removed
/// meanwhile, nothing of it is written again.
public struct DraftPictureFiles: Sendable {
  private static let list = "pictures.json"
  private let directory: URL

  public init(directory: URL) { self.directory = directory }

  /// The pictures of the draft, in order.
  public func pictures(at place: DraftPlace) -> [DraftPicture] {
    let folder = folder(of: place)
    guard let data = try? Data(contentsOf: folder.appending(path: Self.list)),
      let listed = try? JSONDecoder().decode([DraftPicture].self, from: data)
    else { return [] }
    let names = Self.names(in: folder)
    return listed.filter { names.contains($0.sha256) }
  }

  /// Deletes the files that are not on the draft's list: a crash can leave one. Only while nothing is being added to it.
  public func removeStrays(at place: DraftPlace) {
    let pictures = pictures(at: place)
    guard !pictures.isEmpty else { return removeAll(at: place) }
    for name in Self.names(in: folder(of: place)).subtracting(pictures.map(\.sha256)) where name != Self.list {
      remove(name, at: place)
    }
  }

  /// Keeps the file; it belongs to the draft once the list has it (`save(_:at:)`).
  public func write(_ picture: PreparedPicture, at place: DraftPlace) throws {
    try makeFolder(of: place)
    try picture.file.write(to: folder(of: place).appending(path: picture.sha256), options: .atomic)
  }

  /// Keeps the list of the draft's pictures; without any, nothing is left of it.
  public func save(_ pictures: [DraftPicture], at place: DraftPlace) throws {
    guard !pictures.isEmpty else { return removeAll(at: place) }
    try makeFolder(of: place)
    try JSONEncoder().encode(pictures).write(to: folder(of: place).appending(path: Self.list), options: .atomic)
  }

  public func file(of picture: DraftPicture, at place: DraftPlace) throws -> Data {
    try Data(contentsOf: folder(of: place).appending(path: picture.sha256))
  }

  public func remove(_ sha256: String, at place: DraftPlace) {
    try? FileManager.default.removeItem(at: folder(of: place).appending(path: sha256))
  }

  public func removeAll(at place: DraftPlace) {
    try? FileManager.default.removeItem(at: folder(of: place))
  }

  /// The places whose draft has pictures.
  public func places() -> [DraftPlace] {
    Self.names(in: directory).compactMap(Self.place).filter { !pictures(at: $0).isEmpty }
  }

  private static func names(in folder: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
  }

  private func makeFolder(of place: DraftPlace) throws {
    let folder = folder(of: place)
    guard !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  }

  private func folder(of place: DraftPlace) -> URL {
    directory.appending(path: Self.name(of: place), directoryHint: .isDirectory)
  }

  private static func name(of place: DraftPlace) -> String {
    switch place {
    case .newPost: "new"
    case .reply(let id): "reply-" + id.hex
    case .quote(let id): "quote-" + id.hex
    }
  }

  private static func place(_ name: String) -> DraftPlace? {
    if name == "new" { return .newPost }
    guard let id = EventID(hex: String(name.dropFirst(6))) else { return nil }
    return name.hasPrefix("reply-") ? .reply(to: id) : name.hasPrefix("quote-") ? .quote(of: id) : nil
  }
}
