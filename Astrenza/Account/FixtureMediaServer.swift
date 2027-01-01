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

  /// A made-up preview server at `pictures.example.com`, for the fixture accounts and the tests: no network. Its copies
  /// are drawn (`FixturePictures`) and always weigh 312 KB, and it knows the pages of `FixtureTimeline.linked`. Their own
  /// sites answer too, but for a server that fails, which then stands for a phone that reaches nobody.
  final class FixtureMediaServer: Sendable {
    enum Kind: Sendable {
      /// Lets everybody in.
      case open
      /// Belongs to whoever asks.
      case own
      /// Lets the accounts in that signed in, until the end of January 2027.
      case accounts
      /// Lets nobody in whose key it was not sent.
      case list
      /// Knows everybody and hands over nothing until midnight: the day's amount is used up.
      case usedUp
      case silent
      /// Knows what its pictures look like, and hands over none of them.
      case slow
    }

    static let address = "pictures.example.com"
    /// The one picture its own site does not hand over to a server.
    static let refused = "https://media.example.com/snow.jpg"

    let signIns = InMemoryMediaServerSignInStore()
    private let kind: Mutex<Kind>
    private let asked = Mutex<[(what: String, person: PublicKey)]>([])
    private let patience: Duration
    /// How long a picture takes from its own site.
    private let pictureTakes: Duration
    /// Where slow pictures come to, for all lists, as in the app: the rows read the cache of the list made last, which
    /// may be another one by then.
    private let slow = Mutex<ImageCache?>(nil)

    init(_ kind: Kind, patience: Duration = .seconds(70), pictureTakes: Duration = .zero) {
      self.kind = Mutex(kind)
      self.patience = patience
      self.pictureTakes = pictureTakes
    }

    func becomes(_ new: Kind) { kind.withLock { $0 = new } }

    /// The pictures and pages it was asked for, or "status" or "usage", and by whom.
    var requests: [(what: String, person: PublicKey)] { asked.withLock { $0 } }

    var parts: MediaServerParts {
      MediaServerParts(
        signIns: signIns,
        environment: MediaServerEnvironment(
          ask: { request, _ throws(HTTPSLoadError) in
            if self.kind.withLock({ $0 == .slow }), request.url.lastPathComponent == "picture" {
              try? await Task.sleep(for: .seconds(3_600))
              throw .timedOut
            }
            return try self.answer(request)
          },
          unixNow: { Int64(Date.now.timeIntervalSince1970) },
          now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) }),
        patience: patience)
    }

    private func answer(_ request: MediaServerRequest) throws(HTTPSLoadError) -> HTTPSResource {
      let kind = kind.withLock { $0 }
      let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let call = request.url.lastPathComponent
      let address = query.first { $0.name == "url" }?.value ?? call
      guard request.url.host() == Self.address,
        let phone = Self.event(request.headers["Authorization"]?.replacing("Nostr ", with: ""))
      else { throw .network }
      let grant = Self.event(request.headers["Nostr-Grant"])
      let person = grant?.pubkey ?? phone.pubkey
      asked.withLock { $0.append((address, person)) }
      if kind == .silent { throw .timedOut }
      let isAllowed = kind != .list && (kind != .accounts || grant != nil)
      if call == "status" {
        let until = kind == .accounts && isAllowed ? #""2027-02-01T00:00:00Z""# : "null"
        return Self.json(
          """
          {"version":"1.0.0","person":"\(person.hex)","allowed":\(isAllowed),"until":\(until),
          "can":["picture","preview","facts","usage"]}
          """)
      }
      guard isAllowed else { return Self.refusal(403, "not_allowed") }
      if call == "usage" { return Self.json(kind == .own ? Self.ownersUsage : Self.usage) }
      guard kind != .usedUp else { return Self.refusal(429, "limit", ["retry-after": "40000"]) }
      switch call {
      case "preview": return Self.json(Self.page(address))
      // Only what it was asked for is read of it.
      case "facts": return Self.json(FixtureTimeline.pictureFacts)
      default: return Self.copy(of: address)
      }
    }

    private static func page(_ address: String) -> String {
      FixtureTimeline.linkedPages[address] ?? #"{"status":"failed","reason":"refused","keep":21600}"#
    }

    private static func copy(of address: String) -> HTTPSResource {
      guard address != refused, let copy = picture(address) else { return refusal(422, "refused") }
      let isTall = number(address).isMultiple(of: 2)
      return HTTPSResource(
        // What follows a picture's end is not read.
        body: copy + Data(count: max(0, 312_000 - copy.count)), mediaType: "image/jpeg",
        headers: ["picture-size": isTall ? "900x1200" : "1600x1200", "picture-bytes": "3120442"])
    }

    private static let amounts = """
      "today":{"sent":38000000,"fetched":900000000,"originals":410000000},
      "month":{"sent":612000000,"fetched":9000000000,"originals":7400000000}
      """
    private static let usage = "{\(amounts),\"left\":{\"sent\":462000000,\"fetched\":4100000000}}"
    private static let ownersUsage = """
      {\(amounts),"left":null,"server":{"today":{"sent":121000000},"month":{"sent":2900000000},
      "cache":{"bytes":3200000000,"limit":4294967296}}}
      """

    private static func json(_ text: String) -> HTTPSResource {
      HTTPSResource(body: Data(text.utf8), mediaType: "application/json")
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
      let pictureTakes = pictureTakes
      let made = ImageCache(
        pixelSizes: ImageCache.appPixelSizes, directory: nil, ended: ImageCache.tellDisplay
      ) { url, _ in
        guard (try? await Task.sleep(for: pictureTakes)) != nil else { return .failed }
        // In other colours, so that one sees who handed it over.
        let picture = isReached ? FixturePictures.photo(Self.number(url.absoluteString) + 2) : nil
        return picture.map(ImageCache.Download.bytes) ?? .failed
      }
      let images = slow.withLock { slow in
        if pictureTakes > .zero { slow = slow ?? made }
        return slow ?? made
      }
      ResolverDisplay.shared.images = images
      return Resolvers(
        environment: Resolvers.Environment(
          lookUpProfiles: { [sync] in await sync.lookUpProfiles($0, for: .screen) },
          lookUpNotes: { [sync] in await sync.lookUpNotes($0, hints: $1, tapped: $2) }, nip05: FixtureNIP05(),
          images: images,
          previews: LinkPreviewLoader(ended: LinkPreviewLoader.tellDisplay) { url throws(HTTPSLoadError) in
            guard isReached else { throw .network }
            return try await FixtureTimeline.page(at: url)
          },
          memory: ResolverMemory(), now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) },
          pictures: route))
    }
  }

  /// The fixture accounts with a preview server.
  struct FixtureMediaMode {
    let server: FixtureMediaServer
    /// The account uses it already.
    var isConnected = false
    var isOnMobileData = false
    var posts = FixtureTimeline.waitingPictures + FixtureTimeline.picturedAuthors

    /// `account-writer-media-server`: the server lets the account in once it signed in; `account-media-server`: one that
    /// only reads, on a server that does not know its phone; `account-media-server-mobile`: on mobile data, with a server
    /// that lets everybody in; `account-media-server-links`: there too, with the account's own server and posts with
    /// links; `account-media-server-facts`: pictures nothing was said of, still on their way from a server that knows
    /// what they look like; `account-media-server-fails`: on mobile data with one that does not answer;
    /// `account-late-pictures`: none, and a list of pictures that take a moment; `account-late-links`: none, and links to
    /// pages of which one takes for ever; `account-cards`: none, and a post with many quotes and links;
    /// `account-writer-rows`: none, but the address servers answer.
    init?(_ mode: String) {
      switch mode {
      case "account-writer-media-server": self.init(server: FixtureMediaServer(.accounts))
      case "account-media-server": self.init(server: FixtureMediaServer(.list))
      case "account-media-server-mobile":
        self.init(server: FixtureMediaServer(.open), isConnected: true, isOnMobileData: true)
      case "account-media-server-links":
        self.init(server: FixtureMediaServer(.own), isConnected: true, isOnMobileData: true)
        posts = FixtureTimeline.linked + FixtureTimeline.picturedAuthors
      case "account-media-server-facts":
        self.init(server: FixtureMediaServer(.slow), isConnected: true)
        posts = FixtureTimeline.unsaidPictures
      case "account-media-server-fails":
        self.init(
          server: FixtureMediaServer(.silent, patience: .seconds(1)), isConnected: true, isOnMobileData: true)
      case "account-late-pictures":
        self.init(server: FixtureMediaServer(.open, pictureTakes: .seconds(3)))
        posts = FixtureTimeline.latePictures
      case "account-late-links", "account-cards":
        self.init(server: FixtureMediaServer(.open))
        posts =
          mode == "account-cards"
          ? FixtureTimeline.manyCards : FixtureTimeline.lateLinks + FixtureTimeline.picturedAuthors
      case "account-writer-rows":
        self.init(server: FixtureMediaServer(.silent))
        posts = FixtureTimeline.rows(now: Int64(Date.now.timeIntervalSince1970))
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
