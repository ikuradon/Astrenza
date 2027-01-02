import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import PushCore

/// The protocol's own fixtures (`Fixtures/README.md`): one phone, one person, two push servers and a bridge.
enum PushFixtures {
  static func read(_ name: String) throws -> PushJSON {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures").appendingPathComponent(name + ".json")
    return try #require(PushJSON(try Data(contentsOf: url)))
  }

  static let bridge: PushOrigin = {
    guard let bridge = PushOrigin("bridge.example.org") else { preconditionFailure("it is an address") }
    return bridge
  }()
  static let build = PushBuild(bridge: bridge, suggested: nil, hasOneOperator: false, environment: .production)
  static let relay = RelayURL("wss://relay.example.com")
  static let device = String(repeating: "ab", count: 32)

  /// The server of the fixtures, with what a test changes of its document.
  static func server(
    _ host: String = "push.example.com", _ change: (inout [String: PushJSON]) -> Void = { _ in }
  ) throws -> PushServerDocument {
    guard case .object(var members)? = try read("documents")["gateway"]?["body"] else { throw Missing() }
    if host != "push.example.com" {
      members["vapid_public_key"] = try read("keys")["gateways"]?.list?.last?["vapid_public_key"]
      members["api"] = .text("https://\(host)/v1")
    }
    change(&members)
    return try PushServerDocument(
      PushAnswer(status: 200, body: PushJSON.object(members).data), from: try #require(PushOrigin(host)))
  }

  /// The answer to a request, as `answers.json` or `errors.json` has it, by its place among those to that request.
  static func answer(
    _ side: String, _ request: String, _ place: Int = 0, in file: String = "answers"
  ) throws -> PushAnswer {
    let all = try #require(try read(file)[side]?.list).filter { $0["request"]?.text == request }
    return try answer(all[place])
  }

  static func answer(_ json: PushJSON) throws -> PushAnswer {
    PushAnswer(
      status: Int(try #require(json["status"]?.number)), body: json["body"]?.data ?? Data(),
      retryAfter: json["headers"]?["retry-after"]?.text)
  }

  /// Those of `errors.json` that say `word`.
  static func errors(_ side: String, _ word: String) throws -> [PushAnswer] {
    let all = try #require(try read("errors")[side]?.list).filter { $0["body"]?["error"]?.text == word }
    return try #require(all.isEmpty ? nil : all.map(answer))
  }

  static func offer(
    _ server: PushServerDocument, _ choices: AlertChoices = AlertChoices(), readRelays: [RelayURL] = [relay],
    agreed: Set<AlertKind> = []
  ) -> PushOffer {
    PushOffer(
      of: server, by: bridge, for: choices, readRelays: readRelays, messageRelays: readRelays,
      named: Dictionary(uniqueKeysWithValues: readRelays.map { ($0, server.origin) }), agreed: agreed)
  }

  struct Missing: Error {}
}

/// Runs a registration as the app does: a permission, a device token and a signature are given, requests are answered by
/// a made-up bridge and server, and the code comes once it is waited for.
struct PushPhone {
  var run: PushRun
  var record: PushRecord
  let signer: TestSigner
  /// A wrong answer in the place of the usual one, by the path's end, used up one after the other. Nil: nobody answers.
  var odd: [(path: String, answer: PushAnswer?)] = []
  var mayNotify = true
  var device: String? = PushFixtures.device
  var codes = ["right"]
  /// False: the signer says no. `waitsForSigner`: it does not answer until `answerSigner`.
  var signs = true
  var waitsForSigner = false
  /// What the made-up server has for the account, as the status of the next registration says.
  var created = 201
  /// What time it is.
  var now: Int64 = 1_764_720_000
  private(set) var sent: [PushRequest] = []
  private(set) var signed: [EventDraft] = []
  private(set) var phases: [PushRun.Phase] = []

  init(
    _ server: PushServerDocument, _ signer: TestSigner, record: PushRecord? = nil,
    choices: AlertChoices = AlertChoices(),
    lists: [Event] = [], agreed: Set<AlertKind> = [], purpose: PushRun.Purpose = .register
  ) throws {
    let order =
      purpose == .mend
      ? PushRun.Order(mending: signer.publicKey, at: server, build: PushFixtures.build)
      : try #require(
        PushRun.Order(
          server, PushFixtures.offer(server, choices, agreed: agreed), build: PushFixtures.build,
          account: signer.publicKey, lists: lists, purpose: purpose))
    let record = record ?? PushRecord(server: server.origin)
    (self.record, self.signer) = (record, signer)
    run = PushRun(order, record)
  }

  var paths: [String] { sent.map { "\($0.method.rawValue) \($0.url.path)" } }

  func bodies(_ path: String) -> [PushJSON] {
    sent.filter { $0.url.path.hasSuffix(path) }.compactMap { $0.body.flatMap(PushJSON.init) }
  }

  mutating func begin() throws { try step(.begin) }

  mutating func step(_ input: PushRun.Input) throws {
    var inputs = [input]
    while !inputs.isEmpty {
      for command in run.step(inputs.removeFirst(), now: now) {
        switch command {
        case .askPermission: inputs.append(.permission(mayNotify))
        case .askDevice: inputs.append(.device(device))
        case .send(let request): inputs.append(.answer(try answer(request)))
        case .awaitPush: if run.phase == .working(.code), !codes.isEmpty { inputs.append(.code(codes.removeFirst())) }
        case .sign(let draft):
          signed.append(draft)
          if !waitsForSigner { inputs.append(.signed(signs ? signature(of: draft) : nil)) }
        case .keep(let change): record.take(change)
        }
      }
      phases.append(run.phase)
    }
  }

  mutating func answerSigner() throws { try step(.signed(signature(of: try #require(signed.last)))) }

  private func signature(of draft: EventDraft) -> Event {
    signer.sign(createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: "")
  }

  private mutating func answer(_ request: PushRequest) throws -> PushAnswer? {
    sent.append(request)
    if let place = odd.firstIndex(where: { request.url.path.hasSuffix($0.path) }) {
      return odd.remove(at: place).answer
    }
    return if request.url.path.hasPrefix("/v1/handles") { try bridge(request) } else { server(request) }
  }

  private func bridge(_ request: PushRequest) throws -> PushAnswer? {
    // Another handle than the one that is registered already answers alike.
    let handle = "/v1/handles/h-test-0001"
    let path = request.url.path.replacingOccurrences(of: "h-test-0002", with: "h-test-0001")
    switch "\(request.method.rawValue) \(path)" {
    case "POST /v1/handles":
      // For the key it was asked for, as a bridge does.
      guard case .object(var members)? = try PushFixtures.answer("bridge", "POST /v1/handles").json else { return nil }
      members["vapid_public_key"] = request.body.flatMap(PushJSON.init)?["vapid_public_key"]
      if !record.registrations.values.allSatisfy({ $0.id == nil }) { members["handle"] = "h-test-0002" }
      return PushAnswer(status: 201, body: PushJSON.object(members).data)
    case "POST \(handle)/verify":
      if request.body.flatMap(PushJSON.init)?["code"]?.text != "right" {
        return try PushFixtures.answer("bridge", "POST /v1/handles/h-test-0001/verify", in: "errors")
      }
      return try PushFixtures.answer("bridge", "POST /v1/handles/h-test-0001/verify")
    case "POST \(handle)/proof": return try PushFixtures.answer("bridge", "POST /v1/handles/h-test-0001/proof")
    case "PUT \(handle)/token": return try PushFixtures.answer("bridge", "PUT /v1/handles/h-test-0001/token", 1)
    default: return PushAnswer(status: 204, body: Data())
    }
  }

  private func server(_ request: PushRequest) -> PushAnswer {
    if request.method == .patch || request.url.path == "/v1/subscriptions" { return registered(request) }
    guard request.url.path.hasSuffix("/endpoint") else { return PushAnswer(status: 204, body: Data()) }
    return PushAnswer(
      status: 200, body: PushJSON.object(["status": "active", "expires_at": .number(now + 2_592_000)]).data)
  }

  /// A server stores what it is asked for and says so.
  private func registered(_ request: PushRequest) -> PushAnswer {
    let body = request.body.flatMap(PushJSON.init)
    var members: [String: PushJSON] = [
      "id": "c3Vic2NyaXB0aW9u", "status": "active", "generation": body?["generation"] ?? .number(1),
      "expires_at": .number(now + 2_592_000),
      "preferences": created == 200 ? ["categories": .list(["reply"])] : body?["preferences"] ?? .null,
    ]
    if request.method == .post { members["token"] = .text("token-\(sent.count)") }
    return PushAnswer(status: request.method == .post ? created : 200, body: PushJSON.object(members).data)
  }
}
