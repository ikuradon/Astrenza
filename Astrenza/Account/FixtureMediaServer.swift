#if DEBUG
  import AccountKeys
  import AstrenzaCore
  import Foundation
  import HTTPFetch
  import MediaServerCore
  import NostrKit
  import RelayCore
  import RelayPool
  import ResolverCore
  import Resolvers
  import Synchronization

  /// A made-up picture server at `pictures.example.com`, for the fixture accounts and the tests: no network. Its copies
  /// are drawn (`FixturePictures`) and always weigh 312 KB. The pictures' own sites answer too, but for a server that
  /// fails, which then stands for a phone that reaches nobody.
  final class FixtureMediaServer: Sendable {
    enum Kind: Sendable {
      /// Lets everybody in.
      case open
      /// Lets the accounts in that signed in, until the end of January 2027.
      case accounts
      /// Lets nobody in whose key it was not sent.
      case list
      /// Knows everybody and hands over nothing until midnight: the day's amount is used up.
      case usedUp
      case silent
    }

    static let address = "pictures.example.com"
    /// The one picture its own site does not hand over to a server.
    static let refused = "https://media.example.com/snow.jpg"

    let signIns = InMemoryMediaServerSignInStore()
    private let kind: Mutex<Kind>
    private let asked = Mutex<[(what: String, person: PublicKey)]>([])
    private let patience: Duration

    init(_ kind: Kind, patience: Duration = .seconds(70)) {
      self.kind = Mutex(kind)
      self.patience = patience
    }

    func becomes(_ new: Kind) { kind.withLock { $0 = new } }

    /// The pictures it was asked for, or "status", and by whom.
    var requests: [(what: String, person: PublicKey)] { asked.withLock { $0 } }

    var parts: MediaServerParts {
      MediaServerParts(
        signIns: signIns,
        environment: MediaServerEnvironment(
          ask: { request, _ throws(HTTPSLoadError) in try self.answer(request) },
          unixNow: { Int64(Date.now.timeIntervalSince1970) },
          now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) }),
        patience: patience)
    }

    private func answer(_ request: MediaServerRequest) throws(HTTPSLoadError) -> HTTPSResource {
      let kind = kind.withLock { $0 }
      let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let picture = query.first { $0.name == "url" }?.value
      guard request.url.host() == Self.address,
        let phone = Self.event(request.headers["Authorization"]?.replacing("Nostr ", with: ""))
      else { throw .network }
      let grant = Self.event(request.headers["Nostr-Grant"])
      let person = grant?.pubkey ?? phone.pubkey
      asked.withLock { $0.append((picture ?? "status", person)) }
      let isAllowed: Bool
      switch kind {
      case .silent: throw .timedOut
      case .open, .usedUp: isAllowed = true
      case .accounts: isAllowed = grant != nil
      case .list: isAllowed = false
      }
      guard let picture else {
        let until = kind == .accounts && isAllowed ? #""2027-02-01T00:00:00Z""# : "null"
        let status =
          #"{"version":"1.0.0","person":"\#(person.hex)","allowed":\#(isAllowed),"until":\#(until),"can":["picture"]}"#
        return HTTPSResource(body: Data(status.utf8), mediaType: "application/json")
      }
      guard isAllowed else { return Self.refusal(403, "not_allowed") }
      guard kind != .usedUp else { return Self.refusal(429, "limit", ["retry-after": "40000"]) }
      guard picture != Self.refused, let copy = Self.picture(picture) else { return Self.refusal(422, "refused") }
      let isTall = Self.number(picture).isMultiple(of: 2)
      return HTTPSResource(
        // What follows a picture's end is not read.
        body: copy + Data(count: max(0, 312_000 - copy.count)), mediaType: "image/jpeg",
        headers: ["picture-size": isTall ? "900x1200" : "1600x1200", "picture-bytes": "3120442"])
    }

    private static func refusal(_ status: Int, _ word: String, _ headers: [String: String] = [:]) -> HTTPSResource {
      HTTPSResource(body: Data(), mediaType: nil, status: status, headers: headers.merging(["x-reason": word]) { $1 })
    }

    private static func event(_ encoded: String?) -> Event? {
      guard let encoded else { return nil }
      let base64 = encoded.replacing("-", with: "+").replacing("_", with: "/")
      let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
      return Data(base64Encoded: padded).flatMap { try? Event(json: Array($0)) }
    }

    /// Another scene for each name, in the shape the fixtures' posts state.
    private static func number(_ url: String) -> Int {
      let name = url.split(separator: "/").last.map(String.init) ?? url
      return ["leaves.jpg": 2, "lamp.jpg": 4, "sea.jpg": 3].first { $0.key == name }?.value ?? name.utf8.count * 2 + 1
    }

    private static func picture(_ url: String) -> Data? { FixturePictures.photo(number(url)) }

    // MARK: - The lists

    /// Resolvers whose pictures come by `route`, from this server or from sites that are made up as well.
    @MainActor
    func resolvers(for sync: any AccountSync, by route: PictureRoute) -> Resolvers {
      let isReached = kind.withLock { $0 != .silent }
      let images = ImageCache(
        pixelSizes: ImageCache.appPixelSizes, directory: nil, ended: ImageCache.tellDisplay
      ) { url, _ in
        // In other colours, so that one sees who handed it over.
        let picture = isReached ? FixturePictures.photo(Self.number(url.absoluteString) + 2) : nil
        return picture.map(ImageCache.Download.bytes) ?? .failed
      }
      ResolverDisplay.shared.images = images
      return Resolvers(
        environment: Resolvers.Environment(
          lookUpProfiles: { [sync] in await sync.lookUpProfiles($0).found },
          lookUpNotes: { [sync] in await sync.lookUpNotes($0, hints: $1, tapped: $2) }, nip05: FixtureNIP05(),
          images: images, previews: LinkPreviewLoader { _ throws(HTTPSLoadError) in throw .network },
          memory: ResolverMemory(), now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) },
          pictures: route))
    }
  }

  /// The fixture accounts with a picture server.
  struct FixtureMediaMode {
    let server: FixtureMediaServer
    /// The account uses it already.
    var isConnected = false
    var isOnMobileData = false

    /// `account-writer-media-server`: the server lets the account in once it signed in; `account-media-server`: one that
    /// only reads, on a server that does not know its phone; `account-media-server-mobile`: on mobile data, with a server
    /// that lets everybody in; `account-media-server-fails`: there too, with one that does not answer.
    init?(_ mode: String) {
      switch mode {
      case "account-writer-media-server": self.init(server: FixtureMediaServer(.accounts))
      case "account-media-server": self.init(server: FixtureMediaServer(.list))
      case "account-media-server-mobile":
        self.init(server: FixtureMediaServer(.open), isConnected: true, isOnMobileData: true)
      case "account-media-server-fails":
        self.init(
          server: FixtureMediaServer(.silent, patience: .seconds(1)), isConnected: true, isOnMobileData: true)
      default: return nil
      }
    }

    private init(server: FixtureMediaServer, isConnected: Bool = false, isOnMobileData: Bool = false) {
      (self.server, self.isConnected, self.isOnMobileData) = (server, isConnected, isOnMobileData)
    }
  }

  extension FixtureTimeline {
    /// Newer profiles of the authors of `waitingPictures`, with a picture of themselves.
    static let picturedAuthors = (2...6).map { author in
      event(
        author: author, at: start + 1, kind: 0, tags: [],
        content: """
          {"name":"Example Author \(author)","picture":"https://media.example.com/author\(author).jpg"}
          """)
    }
  }
#endif
