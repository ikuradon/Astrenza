#if DEBUG
  import CryptoKit
  import Foundation
  import HTTPFetch
  import NostrCrypto
  import NostrKit
  import StoreCore
  import Synchronization

  /// A Blossom server in memory, where the app's loader would go: it takes a file only with the account's signed word for
  /// this file on this server (BUD-11), and says where it is (BUD-02). Nothing leaves the device.
  final class FixturePictureServer: Sendable {
    struct Upload: Sendable {
      let file: Data
      let account: PublicKey
      let host: String
    }

    private struct State {
      var uploads: [Upload] = []
      var refusals: [Int: HTTPSLoadError] = [:]
      var asked = 0
      var isSilent = false
      var address: String?
    }

    private let state = Mutex(State())
    /// Gets each file it took and the address it gave.
    private let taken: @Sendable (Data, String) async -> Void

    init(taken: @escaping @Sendable (Data, String) async -> Void) { self.taken = taken }

    /// The files it took, in order.
    var uploads: [Upload] { state.withLock { $0.uploads } }
    /// How many it was asked to take.
    var asked: Int { state.withLock { $0.asked } }

    /// Refuses the upload with this number, counted from one.
    func refuse(_ number: Int, with error: HTTPSLoadError) { state.withLock { $0.refusals[number] = error } }

    /// Answers nothing until it is told to go on; the uploads that wait then fail.
    func setSilent(_ isSilent: Bool) { state.withLock { $0.isSilent = isSilent } }

    /// Says every file is at this address, whatever file it is; nil: where it is.
    func setAddress(_ address: String?) { state.withLock { $0.address = address } }

    func receive(_ upload: HTTPSUpload, _ url: URL) async throws(HTTPSLoadError) -> HTTPSResource {
      let (refusal, isSilent) = state.withLock { state in
        state.asked += 1
        return (state.refusals[state.asked], state.isSilent)
      }
      // Long enough for the composer to say what it is doing.
      LoadProgress.went(0.5)
      try? await Task.sleep(for: isSilent ? .seconds(3600) : .milliseconds(400))
      LoadProgress.went(1)
      if Task.isCancelled { throw .network }
      if let refusal { throw refusal }
      let hash = SHA256.hash(data: upload.body).map { String(format: "%02x", $0) }.joined()
      guard url.path() == "/upload", let host = url.host(), let word = Self.word(upload),
        Self.allows(word, hash, host)
      else { throw .status(401) }
      let address = state.withLock { state in
        state.uploads.append(Upload(file: upload.body, account: word.pubkey, host: host))
        return state.address ?? "https://cdn.example.com/\(hash)" + (upload.mediaType == "image/png" ? ".png" : ".jpg")
      }
      await taken(upload.body, address)
      let answer = """
        {"url":"\(address)","sha256":"\(hash)","size":\(upload.body.count),\
        "type":"\(upload.mediaType)","uploaded":1700000000}
        """
      return HTTPSResource(body: Data(answer.utf8), mediaType: "application/json")
    }

    private static func word(_ upload: HTTPSUpload) -> Event? {
      guard let header = upload.headers["Authorization"], header.hasPrefix("Nostr "),
        case let word = String(header.dropFirst(6)).replacing("-", with: "+").replacing("_", with: "/"),
        let json = Data(base64Encoded: word),
        let event = try? Event(json: json), VerifiedEvent(verifying: event) != nil
      else { return nil }
      return event
    }

    private static func allows(_ word: Event, _ hash: String, _ host: String) -> Bool {
      func values(_ name: String) -> [String?] { word.tags(named: name).map(\.value) }
      let now = Int64(Date.now.timeIntervalSince1970)
      let expiration = values("expiration").first.flatMap { $0.flatMap(Int64.init) } ?? 0
      return word.kind == 24_242 && values("t") == ["upload"] && values("x") == [hash] && values("server") == [host]
        && word.createdAt < now && expiration > now
    }
  }
#endif
