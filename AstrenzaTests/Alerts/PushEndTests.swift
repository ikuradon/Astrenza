import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import PushCore
import Testing

@testable import Astrenza

/// What the user took back or never gave, whatever is on its way then and whatever a push server answers (docs/spec.md,
/// "Push servers").
@MainActor @Suite(.hangCap)
struct PushEndTests {
  enum WayOut: CaseIterable, Sendable {
    case anotherWay, accountOff, accountRemoved
  }

  private final class Signatures { var made = 0 }

  private static let register = "POST push.example.com/v1/subscriptions"
  private static let registration = "push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u"
  private static let handle = "DELETE bridge.example.org/v1/handles/handle-1"
  private let backend: FixtureAccountBackend
  private let server = FixturePushServer(pause: .zero)
  private let signatures = Signatures()
  private let alerts: Alerts
  private let place: PushServers.Place
  private var push: PushServers { alerts.push }

  init() throws {
    backend = try #require(
      FixtureAccountBackend.fromLaunchArguments([FixtureAccountBackend.launchArgument, "account-writer-push"]))
    backend.push = server.parts()
    alerts = Alerts(backend: backend, center: FakeAlertCenter(), isInFront: { false }, now: { 1_800_000_000 })
    place = PushServers.Place(
      server: try #require(PushOrigin("push.example.com")), account: FixtureData.writerKey.publicKey)
    server.phone = { [weak alerts] in alerts?.push }
    alerts.push.sign = { [signatures] account, draft throws(WriteProblem) in
      signatures.made += 1
      let key = account == FixtureData.writerKey.publicKey ? FixtureData.writerKey : FixtureSigner.own
      do { return try key.sign(draft) } catch { throw .notSigned }
    }
  }

  private func count(_ asked: String) -> Int { server.asked.count { $0 == asked } }

  private func begin() async {
    await alerts.choose(.push)
    await push.read(place.server)
    await push.turnOn(place)
  }

  private func leave(by way: WayOut) throws {
    switch way {
    case .anotherWay: alerts.leavePushes()
    case .accountOff: alerts.change(place.account) { $0.isOn = false }
    case .accountRemoved:
      try backend.removeAccount(place.account)
      alerts.removed(place.account)
    }
  }

  /// The bridge's silent push comes after the user changed their mind: nobody signs, and the bridge forgets this iPhone.
  @Test(arguments: WayOut.allCases)
  func nothingIsSignedAfterTheWayOut(_ way: WayOut) async throws {
    server.bringsCode = false
    await begin()
    await eventually { push.runs[place]?.machine.phase == .working(.code) }
    try leave(by: way)
    push.codeCame("code")
    await eventually { push.runs.isEmpty }
    try #require(signatures.made == 0)
    await eventually { server.records.records().isEmpty && push.handingBack.isEmpty }
    #expect(count(Self.handle) == 1 && count(Self.register) == 0)
  }

  /// The server was told already. What its answer brings ends the registration, and no refusal is signed for again.
  @Test(arguments: WayOut.allCases, [201, 401])
  func aLateAnswerIsOnlyUsedToEndIt(_ way: WayOut, _ status: Int) async throws {
    if status == 401 {
      server.instead[Self.register] = PushAnswer(status: 401, body: Data(#"{"error":"auth"}"#.utf8))
    }
    server.wasAsked = { asked in if asked == Self.register { try? leave(by: way) } }
    await begin()
    await eventually { count(Self.register) > 0 && push.runs.values.allSatisfy { $0.step == nil } }
    try #require(signatures.made == 1 && push.used(by: place.account).isEmpty)
    await eventually { push.ending.isEmpty && server.records.records().isEmpty }
    #expect(count("DELETE \(Self.registration)") == (status == 201 ? 1 : 0) && count(Self.handle) == 1)
  }

  /// It says that it announces messages and has a list of people, and nobody asked for either.
  @Test func aServerThatStoresMoreIsHandedNothing() async throws {
    let answer: [String: Any] = [
      "id": "c3Vic2NyaXB0aW9u", "token": "token", "status": "active", "generation": 1,
      "preferences": ["categories": ["dm", "post", "reply", "mention", "zap"]],
    ]
    server.instead[Self.register] = PushAnswer(
      status: 201, body: try JSONSerialization.data(withJSONObject: answer))
    alerts.change(place.account) { $0.people = [FixtureData.key(7)] }
    await begin()
    await eventually { push.registration(at: place) != nil && push.runs.isEmpty }
    await push.keepUp()
    await eventually { push.upkeeps.isEmpty }
    await push.keepQuiet(about: try #require(EventID(hex: String(repeating: "a", count: 64))), of: place.account)
    #expect(!server.asked.contains { $0.hasSuffix("/authors") || $0.hasSuffix("/suppress") })
    #expect(push.agreed(at: place).isEmpty && push.state(at: place) == .unsaved && !push.knowsPeople(of: place.account))
  }

  /// Neither the server nor the bridge answered when the first account was turned off. The next one there is a stranger.
  @Test func theNextAccountIsNotKnownByTheOneThatLeft() async throws {
    await begin()
    await eventually { push.state(at: place) == .on }
    let first = server.bodies[Self.register]
    server.instead["DELETE \(Self.registration)"] = .some(nil)
    server.instead[Self.handle] = .some(nil)
    await push.turnOff(place)
    #expect(push.isUnconfirmed(place.server))
    let next = PushServers.Place(server: place.server, account: FixtureSigner.own.publicKey)
    await push.turnOn(next)
    await eventually { push.state(at: next) == .on }
    let second = server.bodies[Self.register]
    #expect(first?["keys"] as? [String: String] != second?["keys"] as? [String: String])
    #expect(first?["endpoint"] as? String != second?["endpoint"] as? String && second?["endpoint"] != nil)
  }
}
