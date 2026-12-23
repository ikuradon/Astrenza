import ContentParser
import Foundation
import HTTPFetch
import NostrKit
import SyncCore

/// Why a picture was not uploaded.
public enum PictureUploadProblem: Error, Hashable, Sendable {
  case load(HTTPSLoadError)
  /// The server took the file and answered something else than where that file is now.
  case badAnswer
}

/// Uploads a file to a Blossom server (BUD-02). The server and its answer are untrusted: what it says the file's address
/// is goes into a post that everybody's app will open.
public struct PictureUploader: Sendable {
  public typealias Send = @Sendable (HTTPSUpload, URL) async throws(HTTPSLoadError) -> HTTPSResource

  /// The answer is a few lines of JSON.
  static let maximumAnswer = 64 << 10
  private let send: Send

  /// Through the loader that every untrusted address goes through. Its timeout must leave room for a slow connection.
  public init(loader: PublicHTTPSLoader) {
    self.init { upload, url throws(HTTPSLoadError) in
      try await loader.upload(upload, to: url, maximumSize: Self.maximumAnswer)
    }
  }

  /// `send` puts the upload to the address and returns the answer.
  public init(send: @escaping Send) { self.send = send }

  /// Uploads `file` and returns its address. `authorization`: the account's signed word to this server for this file
  /// (`EventDraft.uploadAuthorization`).
  public func upload(
    _ file: Data, of picture: DraftPicture, to server: PictureServer, authorization: Event
  ) async throws(PictureUploadProblem) -> String {
    let upload = HTTPSUpload(
      body: file, mediaType: picture.mediaType,
      headers: ["Authorization": Self.header(authorization), "X-SHA-256": picture.sha256])
    let answer: HTTPSResource
    do { answer = try await send(upload, server.uploadAddress) } catch { throw .load(error) }
    guard let address = Self.address(in: answer.body, of: picture.sha256) else { throw .badAnswer }
    return address
  }

  /// The event in URL-safe base64 without padding (BUD-11). Some servers read only padded base64: spaces after the
  /// JSON make its length a multiple of three, which needs no padding, so both read it.
  static func header(_ authorization: Event) -> String {
    var json = Data(authorization.rawJSON)
    while !json.count.isMultiple(of: 3) { json.append(UInt8(ascii: " ")) }
    let encoded = json.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
    return "Nostr " + encoded
  }

  private struct Descriptor: Decodable {
    let url: String
    let sha256: String?
  }

  /// The address a server answered with, if a post may hold it: `https` on a public host, read as one address in a text,
  /// and for this file, as far as the answer names one.
  static func address(in answer: Data, of sha256: String) -> String? {
    guard let descriptor = try? JSONDecoder().decode(Descriptor.self, from: answer),
      descriptor.sha256.map({ $0.lowercased() == sha256 }) ?? true,
      let url = URL(string: descriptor.url, encodingInvalidCharacters: false), PublicURL.loadable(url) != nil,
      hash(in: descriptor.url).map({ $0 == sha256 }) ?? true
    else { return nil }
    let parts = NoteContent(descriptor.url).parts
    guard parts.count == 1, case .url(let link) = parts[0].kind, link.url == descriptor.url else { return nil }
    return descriptor.url
  }

  /// The last hash in the path, where BUD-03 looks for it.
  static func hash(in address: String) -> String? {
    URL(string: address)?.path(percentEncoded: true).lowercased().split { !$0.isHexDigit }.last { $0.count == 64 }
      .map(String.init)
  }
}
