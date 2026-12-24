import AccountKeys
import AstrenzaCore
import Foundation
import HTTPFetch
import MediaServerCore
import NostrCrypto
import NostrKit
import NostrTestSupport
import ResolverCore
import Resolvers
import Synchronization
import Testing

/// A preview server without a network. It reads the sign-in as the real one does and draws its copies.
final class FakeMediaServer: Sendable {
  enum Mood: Sendable {
    case well
    case silent
    case busy
    /// Its status is good, and each picture gets this answer: the day's amount is used up, or pictures alone fail.
    case withoutPictures(Int, String)
    /// Another program answers there.
    case replaced
  }

  struct State: Sendable {
    /// The originals' sizes by their address; any other address fails at its site.
    var pictures: [String: PictureSides] = [:]
    /// What it says of linked pages, by their address; the site of any other one lets no server in.
    var pages: [String: String] = [:]
    /// The blurhashes of `pictures`, by their address.
    var blurhashes: [String: String] = [:]
    /// An older one has no call for facts.
    var knowsFacts = true
    /// How much it says it sent.
    var usage = "{}"
    var mood = Mood.well
    /// What happens on the phone while the server is asked.
    var meanwhile: (@Sendable () -> Void)?
    var isOpen = false
    /// Accounts and phones.
    var allowed: Set<PublicKey> = []
    /// Its own clock, and how the phone's differs from it.
    var now: Int64 = 1_798_095_600
    var phoneAhead: Int64 = 0
    /// The addresses it was asked for, or "status" or "usage", and what it was asked for facts of.
    var asked: [String] = []
    var factsAsked: [[String]] = []
    /// Who asked, by account and by phone, and with which passes.
    var persons: [PublicKey] = []
    var phones: Set<PublicKey> = []
    var passes: Set<EventID> = []
  }

  static let address = "media.example.com"
  let state = Mutex(State())

  var asked: [String] { state.withLock { $0.asked } }

  func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }

  func forget() { set { ($0.asked, $0.factsAsked, $0.persons, $0.phones, $0.passes) = ([], [], [], [], []) } }

  /// The way to it, with the phone's clocks.
  var environment: MediaServerEnvironment {
    MediaServerEnvironment(
      ask: { [self] request, maximumSize throws(HTTPSLoadError) in try answer(request, maximumSize) },
      unixNow: { [self] in state.withLock { $0.now + $0.phoneAhead } },
      now: { [self] in .seconds(state.withLock { $0.now }) })
  }

  private func answer(_ request: MediaServerRequest, _ maximumSize: Int) throws(HTTPSLoadError) -> HTTPSResource {
    let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let items = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
    let pictures = request.body.flatMap { try? JSONDecoder().decode(Question.self, from: $0).pictures }
    let state = state.withLock { state in
      if let pictures {
        state.factsAsked.append(pictures)
      } else {
        state.asked.append(items["url"] ?? request.url.lastPathComponent)
      }
      return state
    }
    #expect(request.url.scheme == "https" && request.url.host() == Self.address)
    state.meanwhile?()
    switch state.mood {
    case .silent: throw .timedOut
    case .busy: return Self.refusal(503, "busy", state)
    case .replaced: return HTTPSResource(body: Data("<html>".utf8), mediaType: "text/html")
    case .well, .withoutPictures: break
    }
    guard let pass = Self.pass(request, now: state.now) else { return Self.refusal(401, "pass", state) }
    let grant = Self.event(request.headers["Nostr-Grant"])
    if let grant, !Self.isGood(grant, for: pass.pubkey, now: state.now) {
      return Self.refusal(401, "sign_in", state)
    }
    let person = grant?.pubkey ?? pass.pubkey
    self.state.withLock {
      $0.persons.append(person)
      $0.phones.insert(pass.pubkey)
      $0.passes.insert(pass.id)
    }
    let isAllowed = state.isOpen || !state.allowed.isDisjoint(with: [person, pass.pubkey])
    if request.url.lastPathComponent == "status" {
      return Self.json(
        #"{"version":"1.0.0","person":"\#(person.hex)","allowed":\#(isAllowed),"until":null,"can":["picture"]}"#, state)
    }
    guard isAllowed else { return Self.refusal(403, "not_allowed", state) }
    if let pictures { return Self.facts(of: pictures, state) }
    return try Self.answer(request.url.lastPathComponent, items, state, maximumSize)
  }

  private static func answer(
    _ call: String, _ items: [String: String], _ state: State, _ maximumSize: Int
  ) throws(HTTPSLoadError) -> HTTPSResource {
    let address = items["url"] ?? ""
    switch call {
    case "usage": return json(state.usage, state)
    case "preview":
      return json(state.pages[address] ?? #"{"status":"failed","reason":"refused","keep":21600}"#, state)
    default:
      if case .withoutPictures(let status, let reason) = state.mood { return refusal(status, reason, state) }
      guard let sides = state.pictures[address] else { return refusal(422, "refused", state) }
      return try copy(of: sides, state.blurhashes[address], items, maximumSize)
    }
  }

  private struct Question: Decodable {
    let pictures: [String]
  }

  private static func facts(of pictures: [String], _ state: State) -> HTTPSResource {
    guard state.knowsFacts else { return refusal(404, "not_found", state) }
    let facts = pictures.compactMap { url in
      state.pictures[url].map { sides in
        #""\#(url)":{"width":\#(sides.width),"height":\#(sides.height),"blurhash":"\#(state.blurhashes[url] ?? "")"}"#
      }
    }
    return json(#"{"pictures":{\#(facts.joined(separator: ","))}}"#, state)
  }

  private static func json(_ text: String, _ state: State) -> HTTPSResource {
    HTTPSResource(body: Data(text.utf8), mediaType: "application/json", headers: ["date": date(state.now)])
  }

  private static func copy(
    of sides: PictureSides, _ blurhash: String?, _ items: [String: String], _ maximumSize: Int
  ) throws(HTTPSLoadError) -> HTTPSResource {
    let side = Int(items["size"] ?? "") ?? 0
    let shown = items["fit"] == "cover" ? min(sides.width, sides.height) : max(sides.width, sides.height)
    let scale = min(1, Double(side) / Double(shown))
    guard
      let copy = try? png(
        width: Int((Double(sides.width) * scale).rounded()), height: Int((Double(sides.height) * scale).rounded()))
    else { throw .network }
    guard copy.count <= maximumSize else { throw .tooLarge }
    var headers = ["picture-size": "\(sides.width)x\(sides.height)", "picture-bytes": "3120442"]
    headers["picture-blurhash"] = blurhash
    return HTTPSResource(body: copy, mediaType: "image/png", headers: headers)
  }

  private static func pass(_ request: MediaServerRequest, now: Int64) -> Event? {
    guard let pass = event(request.headers["Authorization"]?.replacing("Nostr ", with: "")),
      EventVerifier.verify(pass).isValid, pass.tags(named: "server").first?.value == address,
      let ends = pass.tags(named: "expiration").first?.value.flatMap({ Int64($0) }),
      ends > now, ends - pass.createdAt <= 25 * 3_600, pass.createdAt <= now + 120
    else { return nil }
    return pass
  }

  private static func isGood(_ grant: Event, for phone: PublicKey, now: Int64) -> Bool {
    EventVerifier.verify(grant).isValid && grant.createdAt <= now + 120
      && grant.tags(named: "device").first?.value == phone.hex
  }

  private static func refusal(_ status: Int, _ word: String, _ state: State) -> HTTPSResource {
    var headers = ["x-reason": word, "date": date(state.now)]
    // Until midnight.
    if status == 429 { headers["retry-after"] = "40000" }
    return HTTPSResource(body: Data(), mediaType: nil, status: status, headers: headers)
  }

  private static func date(_ time: Int64) -> String {
    Date(timeIntervalSince1970: TimeInterval(time)).formatted(.http)
  }

  private static func event(_ encoded: String?) -> Event? {
    guard let encoded else { return nil }
    let base64 = encoded.replacing("-", with: "+").replacing("_", with: "/")
    let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
    return Data(base64Encoded: padded).flatMap { try? Event(json: Array($0)) }
  }
}

struct PictureSides: Sendable {
  let width: Int
  let height: Int
}

/// The account's signer, which counts what it is asked.
final class CountingSigner: EventSigner {
  private let signer: TestSigner
  private let count = Mutex(0)

  init(_ label: String) { signer = TestSigner(label: label) }

  var publicKey: PublicKey { signer.publicKey }
  var asked: Int { count.withLock { $0 } }

  func sign(_ draft: EventDraft) async throws -> Event {
    count.withLock { $0 += 1 }
    return try signer.accountKey.sign(draft)
  }
}

/// One phone with its pictures, its Keychain and the server.
struct MediaWorld {
  let server = FakeMediaServer()
  /// What the pictures' own sites have.
  let sites: FakeDownloads
  let store = InMemoryMediaServerSignInStore()
  let signer = CountingSigner("media-account")
  let directory = scratchDirectory()
  let images: ImageCache

  static let photo = "https://pics.example.com/photo.jpg"
  static let sizes: [ImageUse: Int] = [.avatar: 240, .media: 1_320, .mediaCell: 880, .emoji: 160, .preview: 1_320]

  init(photo sides: PictureSides = PictureSides(width: 2_000, height: 1_501)) throws {
    let sites = FakeDownloads([Self.photo: try png(width: sides.width, height: sides.height)])
    self.sites = sites
    images = ImageCache(pixelSizes: Self.sizes, directory: directory) { sites.download($0, $1) }
    server.set { $0.pictures[Self.photo] = sides }
  }

  func route(_ network: PictureNetwork = .wifi, settings: MediaServerSettings = MediaServerSettings()) -> PictureRoute {
    PictureRoute(
      account: signer.publicKey, settings: settings, network: network, store: store, environment: server.environment)
  }

  /// A route on a server that takes everybody.
  func openRoute(_ network: PictureNetwork = .wifi) async throws -> PictureRoute {
    server.set { $0.isOpen = true }
    let route = route(network)
    _ = try await route.connect(to: try #require(MediaServerAddress(FakeMediaServer.address)))
    server.forget()
    return route
  }

  /// Pictures the server and their sites have.
  func add(_ count: Int) throws -> [String] {
    let picture = try png(width: 40, height: 30)
    return (0..<count).map { index in
      let url = "https://pics.example.com/\(index).png"
      sites.add(url, picture)
      server.set { $0.pictures[url] = PictureSides(width: 40, height: 30) }
      return url
    }
  }
}

/// A Keychain on a locked device, until it is unlocked.
final class LockedStore: MediaServerSignInStore {
  private let store: any MediaServerSignInStore
  private let isLocked = Mutex(true)

  init(_ store: any MediaServerSignInStore) { self.store = store }

  func unlock() { isLocked.withLock { $0 = false } }

  private func open() throws(AccountKeyError) {
    if isLocked.withLock({ $0 }) { throw .keychain(-25_308) }
  }

  func save(_ signIn: MediaServerSignIn, for account: PublicKey) throws(AccountKeyError) {
    try open()
    try store.save(signIn, for: account)
  }

  func signIn(for account: PublicKey) throws(AccountKeyError) -> MediaServerSignIn? {
    try open()
    return try store.signIn(for: account)
  }

  func remove(for account: PublicKey) throws(AccountKeyError) {
    try open()
    try store.remove(for: account)
  }
}
