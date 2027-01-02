import AlertCore
import CryptoKit
import Foundation
import NostrCrypto
import NostrKit
import PushCore
import RelayCore
import SyncCore
import Testing

@testable import Astrenza

/// What goes on by itself with a push server, what ends it, and what needs its own yes (docs/spec.md, "Push servers").
@MainActor @Suite(.hangCap)
struct PushUpkeepTests {
  /// What time it is, and how often an account was asked to sign.
  private final class World {
    var now: Int64 = 1_800_000_000
    var signed = 0
    var choices = AlertChoices()
  }

  private static let day: Int64 = 86_400
  private static let registration = "push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u"
  private let backend: FixtureAccountBackend
  private let server = FixturePushServer(pause: .zero)
  private let world = World()
  private let me = FixtureData.writerKey.publicKey
  private let place: PushServers.Place
  private let suggested: PushServers.Place

  init() throws {
    backend = try #require(
      FixtureAccountBackend.fromLaunchArguments([FixtureAccountBackend.launchArgument, "account-writer-push"]))
    backend.push = server.parts()
    place = PushServers.Place(server: try #require(PushOrigin("push.example.com")), account: me)
    suggested = PushServers.Place(server: try #require(PushOrigin("push.example.org")), account: me)
  }

  /// As after a launch.
  private func launched() -> PushServers {
    let push = PushServers(backend: backend, center: FakeAlertCenter(), now: { [world] in world.now })
    push.choices = { [world] _ in world.choices }
    push.sign = { [world] _, draft throws(WriteProblem) in
      world.signed += 1
      do { return try FixtureData.writerKey.sign(draft) } catch { throw .notSigned }
    }
    server.phone = { [weak push] in push }
    return push
  }

  private func turnedOn(_ place: PushServers.Place, _ agreed: Set<AlertKind> = []) async -> PushServers {
    let push = launched()
    await push.read(place.server)
    for kind in agreed { push.agree(to: kind, true, at: place) }
    await push.turnOn(place)
    await eventually { push.state(at: place) == .on }
    // What follows a registration by itself is done with this one.
    await push.keepUp()
    await eventually { push.upkeeps.isEmpty }
    return push
  }

  private func count(_ asked: String) -> Int { server.asked.count { $0 == asked } }

  private func refused(_ status: Int, _ word: String) -> PushAnswer {
    PushAnswer(status: status, body: Data(#"{"error":"\#(word)"}"#.utf8))
  }

  // MARK: Going on

  @Test func isRenewedAndHearsOfNewListsWithoutASignature() async throws {
    _ = await turnedOn(place)
    let push = launched()
    let before = server.asked.count
    world.now += 14 * Self.day
    await push.keepUp()
    #expect(server.asked.count == before)
    world.now += Self.day
    let store = try #require(try backend.timelineStore(for: me) as? FixtureEventStore)
    store.add([
      try FixtureData.writerKey.sign(
        EventDraft(kind: 3, content: "", tags: [["p", FixtureData.key(7).hex]], createdAt: world.now))
    ])
    for _ in 1...2 { await push.keepUp() }
    #expect(count("POST \(Self.registration)/renew") == 1 && count("POST \(Self.registration)/lists") == 1)
    #expect(world.signed == 1 && server.records.records().first?.isOn(for: me) == true)
  }

  /// The bridge lost this phone, and the server gets its new address. Apple's name for the phone is looked up with it.
  @Test func aPhoneTheBridgeForgotIsFoundAgain() async {
    _ = await turnedOn(place)
    world.now += Self.day
    server.instead["PUT bridge.example.org/v1/handles/handle-1/token"] = refused(401, "auth")
    let push = launched()
    await push.keepUp(mends: true)
    await eventually { count("PUT \(Self.registration)/endpoint") == 1 && push.runs.isEmpty }
    #expect(server.bodies["PUT \(Self.registration)/endpoint"]?["endpoint"] is String)
    #expect(count("POST bridge.example.org/v1/handles") == 2)
    #expect(world.signed == 1 && push.state(at: place) == .on)
    // Nobody is asked again before the next day.
    let asked = server.asked.count
    await push.keepUp(mends: true)
    #expect(server.asked.count == asked)
  }

  /// It sends with another key now, so it gets another address. Whoever has the old key finds nobody at the old one, which
  /// goes back only after the server had the new one.
  @Test func theOldAddressOfAServerWithANewKeyGoesBack() async throws {
    _ = await turnedOn(place)
    world.now += Self.day
    server.pair = P256.KeyAgreement.PrivateKey()
    let push = launched()
    await push.keepUp(mends: true)
    await eventually { count("PUT \(Self.registration)/endpoint") == 1 && push.runs.isEmpty }
    let old = "DELETE bridge.example.org/v1/handles/handle-1"
    await eventually { count(old) == 1 && push.handingBack.isEmpty }
    let moved = try #require(server.asked.firstIndex(of: "PUT \(Self.registration)/endpoint"))
    #expect(try moved < #require(server.asked.firstIndex(of: old)))
    #expect(push.state(at: place) == .on && world.signed == 1)
    await push.turnOff(place)
    #expect(count(old) == 1 && count("DELETE bridge.example.org/v1/handles/handle-2") == 1)
    #expect(server.records.records().isEmpty)
  }

  /// What looks after one server makes room for what the user taps, and no page shows it.
  @Test func whatGoesOnUnaskedIsInNobodysWay() async {
    _ = await turnedOn(place)
    world.now += Self.day
    (server.namesPhone, server.bringsCode) = (true, false)
    server.instead["PUT bridge.example.org/v1/handles/handle-1/token"] = refused(401, "auth")
    let push = launched()
    await push.keepUp(mends: true)
    await eventually { push.runs[place]?.machine.phase == .working(.code) }
    #expect(!push.isPhoneBusy && push.state(at: place) == .on && push.run(at: place) == nil)
    server.bringsCode = true
    await push.read(suggested.server)
    await push.turnOn(suggested)
    await eventually { push.state(at: suggested) == .on }
    #expect(push.runs[place] == nil)
  }

  @Test func whatTheServerForgotIsTurnedOnByATapAlone() async {
    _ = await turnedOn(place)
    world.now += 20 * Self.day
    server.instead["POST \(Self.registration)/renew"] = refused(404, "not_found")
    let push = launched()
    await push.keepUp(mends: true)
    #expect(push.state(at: place) == .stopped && push.hasStopped && world.signed == 1)
    let asked = server.asked.count
    await push.keepUp(mends: true)
    #expect(server.asked.count == asked)
    await push.read(place.server)
    await push.turnOn(place)
    await eventually { push.state(at: place) == .on }
    #expect(world.signed == 2 && !push.hasStopped)
  }

  // MARK: The end

  /// Off at once, also without an answer, or with one of something in between. The server hears of it at a later launch,
  /// and nothing kept says for whom.
  @Test(arguments: [nil, PushAnswer(status: 404, body: Data("<html>".utf8))])
  func whatCouldNotBeEndedIsTriedAgain(_ answer: PushAnswer?) async {
    let push = await turnedOn(place)
    server.instead["DELETE \(Self.registration)"] = .some(answer)
    await push.turnOff(place)
    #expect(push.state(at: place) == .off && push.isUnconfirmed(place.server))
    // The bridge hands nothing on from there any more.
    #expect(count("DELETE bridge.example.org/v1/handles/handle-1") == 1)
    #expect(server.records.records().first?.registrations.isEmpty == true)

    let next = launched()
    await next.keepUp(mends: true)
    #expect(count("DELETE \(Self.registration)") == 2 && next.isUnconfirmed(place.server))
    server.instead = [:]
    await next.keepUp(mends: true)
    #expect(count("DELETE \(Self.registration)") == 3 && server.records.records().isEmpty)
    #expect(world.signed == 1)
  }

  /// A server that never comes back forgets it by itself, and so does this phone.
  @Test func afterThirtyDaysNothingIsLeft() async {
    let push = await turnedOn(place)
    server.instead["DELETE \(Self.registration)"] = .some(nil)
    server.instead["DELETE bridge.example.org/v1/handles/handle-1"] = .some(nil)
    push.leave(me)
    await push.endLeft()
    #expect(server.records.records().count == 1)
    world.now += 30 * Self.day
    await launched().keepUp()
    // Once more all the same: this iPhone's clock may be wrong.
    #expect(count("DELETE \(Self.registration)") == 2 && server.records.records().isEmpty)
  }

  // MARK: What needs its own yes

  /// Messages come only after a tap, and what the account wrote here itself is not told of.
  @Test func messagesNeedAYes() async throws {
    world.choices.kinds.insert(.message)
    let push = launched()
    await push.read(suggested.server)
    #expect(push.offer(at: suggested)?.kinds.contains(.message) == false)
    #expect(push.offer(at: suggested)?.offersMessages == true)
    let own = try #require(EventID(hex: String(repeating: "a", count: 64)))
    _ = await turnedOn(suggested, [.message])
    let quiet = "POST push.example.org/v1/subscriptions/c3Vic2NyaXB0aW9u/suppress"
    let agreed = launched()
    agreed.open()
    #expect(agreed.state(at: suggested) == .on)
    await agreed.keepQuiet(about: own, of: me)
    #expect(server.bodies[quiet]?["ids"] as? [String] == [own.hex])
    // A server that does not answer holds nobody's message up.
    server.pause = .seconds(600)
    await agreed.keepQuiet(about: own, of: me, limit: .milliseconds(50))
    #expect(count(quiet) == 2 && world.signed == 1)
  }

  /// A server hears of the account's own copy before any relay, and of nobody else's.
  @Test func theOwnCopyWaitsForTheWord() async throws {
    let relays = RecordingCarrier()
    let carrier = QuietCarrier(relays, of: me) { relays.steps.append("quiet \($0.hex)") }
    let wraps = try [FixtureData.key(7), me].map { person in
      try FixtureData.writerKey.sign(
        EventDraft(kind: 1_059, content: "", tags: [["p", person.hex]], createdAt: world.now))
    }
    for wrap in wraps { try await carrier.publish(wrap: wrap) }
    #expect(relays.steps == ["sent \(wraps[0].id.hex)", "quiet \(wraps[1].id.hex)", "sent \(wraps[1].id.hex)"])
  }

  /// Whom the account wants to hear of leaves this phone only for a server it allowed that.
  @Test func chosenPeopleGoWhereItWasAgreed() async {
    world.choices.people = [FixtureData.key(7)]
    _ = await turnedOn(place)
    #expect(!server.asked.contains { $0.hasSuffix("/authors") })
    let push = await turnedOn(suggested, [.post])
    let list = "PUT push.example.org/v1/subscriptions/c3Vic2NyaXB0aW9u/authors"
    #expect(server.bodies[list]?["authors"] as? [String] == [FixtureData.key(7).hex])
    world.choices.people.append(FixtureData.key(8))
    for _ in 1...2 { await push.keepUp() }
    #expect(count(list) == 2 && world.signed == 2)
    #expect(push.knowsPeople(of: me))
  }

  /// A server that takes fewer people than were chosen gets those chosen first, its page says so, and the app goes on
  /// looking for the posts of all of them. Once it takes more it gets the others too.
  @Test func aServerMayTakeFewerPeopleThanWereChosen() async {
    world.choices.people = [9, 7, 8].map(FixtureData.key)
    server.mostPeople = 2
    let push = await turnedOn(suggested, [.post])
    let list = "PUT push.example.org/v1/subscriptions/c3Vic2NyaXB0aW9u/authors"
    #expect(server.bodies[list]?["authors"] as? [String] == [9, 7].map { FixtureData.key($0).hex })
    #expect(push.offer(at: suggested)?.peopleTaken == 2)
    for _ in 1...2 { await push.keepUp() }
    #expect(count(list) == 1)
    server.mostPeople = nil
    let next = launched()
    await next.keepUp()
    #expect(server.bodies[list]?["authors"] as? [String] == [9, 7, 8].map { FixtureData.key($0).hex })
    #expect(next.offer(at: suggested)?.peopleTaken == nil)
  }
}

/// Notes what it is given.
@MainActor
private final class RecordingCarrier: MessageCarrier {
  var steps: [String] = []

  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] { [:] }
  func publish(wrap: Event) async throws { steps.append("sent \(wrap.id.hex)") }
  func discard(_ id: EventID) async {}
}
