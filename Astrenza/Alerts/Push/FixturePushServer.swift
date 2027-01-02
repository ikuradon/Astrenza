#if DEBUG
  import CryptoKit
  import Foundation
  import NostrKit
  import PushCore
  import PushStore
  import RelayCore

  /// Made-up push servers and a bridge in the app's own process: `push.example.com` stands beside the account's first
  /// relay, `push.example.org` is the one this build suggests and has the bridge too, `closed.example.com` lets in whom
  /// it likes, and `paid.example.com` costs something. Nobody is at any other address. What they answer to each request
  /// can be said otherwise (`instead`).
  @MainActor
  final class FixturePushServer {
    /// What was asked, as "POST push.example.com/v1/subscriptions".
    private(set) var asked: [String] = []
    /// What each of them was sent last.
    private(set) var bodies: [String: [String: Any]] = [:]
    /// Another answer than the usual one, by what was asked. Nil as the answer: nobody is there.
    var instead: [String: PushAnswer?] = [:]
    /// Called with what is asked, before it is answered.
    var wasAsked: (String) -> Void = { _ in }
    /// What the servers tell of, in the place of the usual.
    var preferences: [String: Any]?
    /// Whose new posts they tell of, at most.
    var mostPeople: Int?
    /// Whether Apple names the phone, and the bridge's silent push arrives.
    var namesPhone = true
    var bringsCode = true
    /// Who hears of both.
    var phone: @MainActor () -> PushServers? = { AppParts.alerts.push }
    let records = InMemoryPushRecordStore()
    let folder = PushFolder(URL.temporaryDirectory.appending(path: "Push \(UUID())", directoryHint: .isDirectory))
    /// Before every answer.
    var pause: Duration
    private var registered = 0
    private var handles = 0
    /// The account's lists it was given, with their dates.
    private var lists: [[String: Any]] = []
    /// Theirs for the push services.
    var pair = P256.KeyAgreement.PrivateKey()

    init(pause: Duration = .milliseconds(300)) { self.pause = pause }

    func parts(patience: Duration = .seconds(30)) -> PushParts {
      guard let bridge = PushOrigin("bridge.example.org") else { return .none }
      return PushParts(
        build: PushBuild(
          bridge: bridge, suggested: PushOrigin("push.example.org"), hasOneOperator: true, environment: .sandbox),
        records: records, folder: folder, ask: { [self] in await answer($0) },
        page: { relay in
          RelayInformationDocument(
            pushGateway: relay == FixtureData.relays.first ? "https://push.example.com" : nil)
        },
        askDevice: { [self] in
          guard namesPhone else { return }
          Task {
            try? await Task.sleep(for: pause)
            phone()?.deviceCame(Data(repeating: 0xab, count: 32))
          }
        }, patience: patience)
    }

    private func answer(_ request: PushRequest) async -> PushAnswer? {
      let (host, path) = (request.url.host() ?? "", request.url.path())
      let asked = "\(request.method.rawValue) \(host)\(path)"
      self.asked.append(asked)
      let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      bodies[asked] = body
      wasAsked(asked)
      if pause > .zero { try? await Task.sleep(for: pause) }
      if let other = instead[asked] { return other }
      if host == "bridge.example.org" { return bridge(request.method, path, body) }
      guard ["push", "closed", "paid"].contains(host.prefix { $0 != "." }) else { return nil }
      switch (request.method, path) {
      case (.get, "/.well-known/nostr-push.json"): return Self.json(200, document(of: host))
      case (_, _) where path.hasSuffix("/renew") || path.hasSuffix("/endpoint"):
        return Self.json(200, ["status": "active", "expires_at": 4_000_000_000])
      case (.post, "/v1/subscriptions"), (.patch, _):
        registered += 1
        if let sent = body["lists"] as? [[String: Any]] {
          lists = sent.map { ["kind": $0["kind"] ?? 0, "created_at": $0["created_at"] ?? 0] }
        }
        return Self.json(
          request.method == .post ? 201 : 200,
          [
            "id": "c3Vic2NyaXB0aW9u", "token": "token-\(registered)", "status": "active",
            "generation": body["generation"] ?? 1, "preferences": body["preferences"] ?? [:], "lists": lists,
          ])
      default: return PushAnswer(status: 204, body: Data())
      }
    }

    private func bridge(_ method: PushRequest.Method, _ path: String, _ body: [String: Any]) -> PushAnswer {
      let handle = path.split(separator: "/").dropFirst(2).first.map(String.init) ?? "handle-\(handles + 1)"
      let endpoint = "https://bridge.example.org/v1/apns/sandbox/\(handle)"
      switch (method, path.split(separator: "/").last) {
      case (.post, "handles"):
        handles += 1
        if bringsCode { phone()?.codeCame("code") }
        return Self.json(
          201,
          [
            "handle": handle, "handle_secret": "secret", "endpoint": endpoint,
            "vapid_public_key": body["vapid_public_key"] ?? "", "verification": "pending",
          ])
      case (.post, "proof"):
        let proof: [String: Any] = [
          "pubkey": String(repeating: "1", count: 64), "expires_at": 4_000_000_000,
          "sig": String(repeating: "2", count: 128),
        ]
        return Self.json(200, ["endpoint": endpoint, "bridge_proof": proof])
      case (.delete, _): return PushAnswer(status: 204, body: Data())
      default: return Self.json(200, ["verification": "verified"])
      }
    }

    private func document(of host: String) -> [String: Any] {
      let isSuggested = host == "push.example.org"
      let access = ["closed.example.com": "closed", "paid.example.com": "paid"][host] ?? "open"
      let key = pair.publicKey.x963Representation.base64EncodedString()
        .replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
      return [
        "version": "1", "name": isSuggested ? "Example of this version" : "Example push server",
        "contact": "mailto:operator@example.com", "api": "https://\(host)/v1", "vapid_public_key": key,
        "access": access, "watches_external": isSuggested,
        "limits": ["max_read_relays": 1, "max_authors": mostPeople ?? 1_000],
        "attached_relays": isSuggested ? [] : FixtureData.relays.prefix(1).map(\.string),
        "preferences": preferences ?? [
          "categories": ["reply", "mention", "zap", "repost", "reaction"] + (isSuggested ? ["quote", "dm"] : []),
          "opt_in_categories": isSuggested ? ["post"] : [], "from": ["all", "follows"],
        ],
        "features": ["bridges", "blinded_proof"],
      ]
    }

    private static func json(_ status: Int, _ body: [String: Any]) -> PushAnswer {
      PushAnswer(status: status, body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }
  }
#endif
