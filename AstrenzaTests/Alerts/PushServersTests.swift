import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import PushCore
import Testing

@testable import Astrenza

/// The push servers of the accounts (docs/spec.md, "Notifications"), against made-up ones in this process.
@MainActor @Suite(.hangCap)
struct PushServersTests {
  private let backend: FixtureAccountBackend
  private let server = FixturePushServer(pause: .zero)
  private let center = FakeAlertCenter()
  private let first = FixtureData.writerKey.publicKey
  private let second = FixtureSigner.own.publicKey
  private let found: PushOrigin
  private let suggested: PushOrigin

  init() throws {
    backend = try #require(
      FixtureAccountBackend.fromLaunchArguments([FixtureAccountBackend.launchArgument, "account-writer-push"]))
    found = try #require(PushOrigin("push.example.com"))
    suggested = try #require(PushOrigin("push.example.org"))
  }

  /// With a signer that signs for both at once.
  private func opened(patience: Duration = .seconds(30)) -> PushServers {
    backend.push = server.parts(patience: patience)
    let push = PushServers(backend: backend, center: center, now: { 1_800_000_000 })
    push.choices = { _ in AlertChoices() }
    push.sign = { account, draft throws(WriteProblem) in
      let key = account == FixtureData.writerKey.publicKey ? FixtureData.writerKey : FixtureSigner.own
      do { return try key.sign(draft) } catch { throw .notSigned }
    }
    server.phone = { [weak push] in push }
    return push
  }

  private func place(_ server: PushOrigin, _ account: PublicKey) -> PushServers.Place {
    PushServers.Place(server: server, account: account)
  }

  private func turnOn(_ place: PushServers.Place, _ push: PushServers) async {
    await push.read(place.server)
    await push.turnOn(place)
    await eventually { push.registration(at: place) != nil }
  }

  private func phase(_ place: PushServers.Place, _ push: PushServers) -> PushRun.Phase? {
    push.runs[place]?.machine.phase
  }

  @Test func aServerIsFoundAtARelayAndAskedForNothingBeforeTheTap() async {
    let push = opened()
    await push.look(for: first)
    #expect(push.offered(to: first).map(\.server) == [found, suggested])
    #expect(push.offered(to: first).map(\.reason) == [.relays([FixtureData.relays[0]]), .suggested])
    #expect(push.offer(at: place(found, first))?.watched == [FixtureData.relays[0]])
    #expect(push.offer(at: place(found, first))?.missing == [.quote])
    #expect(server.asked.allSatisfy { $0.hasPrefix("GET ") } && server.records.records().isEmpty)

    await turnOn(place(found, first), push)
    #expect(push.state(at: place(found, first)) == .on && push.runs.isEmpty)
    #expect(
      server.asked.filter { !$0.hasPrefix("GET ") } == [
        "POST bridge.example.org/v1/handles", "POST bridge.example.org/v1/handles/handle-1/verify",
        "POST bridge.example.org/v1/handles/handle-1/proof", "POST push.example.com/v1/subscriptions",
      ])
    // It is there at the next launch.
    let next = opened()
    next.open()
    #expect(next.used(by: first) == [found])
  }

  /// They share its keys and its handle, and the page says that this shows.
  @Test func aSecondAccountNeedsNoSecondHandle() async {
    let push = opened()
    await turnOn(place(found, first), push)
    await turnOn(place(found, second), push)
    #expect(server.asked.count { $0 == "POST bridge.example.org/v1/handles" } == 1)
    #expect(push.others(at: place(found, second)) == [first])

    // The handle goes back only with the last of them.
    await push.turnOff(place(found, first))
    #expect(push.used(by: first).isEmpty && push.used(by: second) == [found])
    #expect(!server.asked.contains("DELETE bridge.example.org/v1/handles/handle-1"))
    push.leave(second)
    await push.endLeft()
    #expect(server.asked.contains("DELETE bridge.example.org/v1/handles/handle-1"))
    #expect(server.records.records().isEmpty)
  }

  @Test func aSignerThatNeverAnswersHoldsUpNobodyElse() async {
    let push = opened()
    let sign = push.sign
    push.sign = { [first] account, draft throws(WriteProblem) in
      if account == first { try? await Task.sleep(for: .seconds(600)) }
      guard let sign else { throw .notReady }
      return try await sign(account, draft)
    }
    await push.read(found)
    await push.turnOn(place(found, first))
    await eventually { phase(place(found, first), push) == .working(.signature) }
    #expect(!push.isPhoneBusy)
    await turnOn(place(suggested, second), push)
    #expect(phase(place(found, first), push) == .working(.signature))
    push.stop(place(found, first))
    #expect(push.runs.isEmpty && push.state(at: place(found, first)) == .off)
  }

  /// Which step it was stays on the page, and the next try goes on from what was reached.
  @Test func aStepThatFailsCanBeTriedAgain() async {
    let (push, place) = (opened(), place(found, first))
    await push.read(found)
    server.namesPhone = false
    center.allows = false
    await push.turnOn(place)
    await eventually { phase(place, push) == .failed(.permission, .notAllowed) }

    center.allows = true
    server.namesPhone = true
    let register = "POST push.example.com/v1/subscriptions"
    server.instead[register] = .some(nil)
    await push.turnOn(place)
    await eventually { phase(place, push) == .failed(.registration, .silence) }
    #expect(push.state(at: place) == .off)
    server.instead = [:]
    await turnOn(place, push)
    #expect(server.asked.count { $0 == "POST bridge.example.org/v1/handles" } == 1)
    #expect(server.asked.count { $0 == register } == 2)
  }

  /// iOS says nothing at all where Apple cannot be reached, and may keep a silent push to itself.
  @Test func whatNeverComesIsSaid() async {
    let (push, place) = (opened(patience: .milliseconds(20)), place(found, first))
    await push.read(found)
    server.namesPhone = false
    await push.turnOn(place)
    await eventually { phase(place, push) == .failed(.device, .noDevice) }

    (server.namesPhone, server.bringsCode) = (true, false)
    await push.turnOn(place)
    await eventually { push.runs[place]?.isLate == true }
    #expect(phase(place, push) == .working(.code) && push.isPhoneBusy)
    push.codeCame("code")
    await eventually { push.registration(at: place) != nil }
  }

  /// The account chose something else, which the server hears of by a tap alone.
  @Test func aChangeIsSavedByATap() async {
    let (push, place) = (opened(), place(found, first))
    await turnOn(place, push)
    #expect(!push.isUnsaved(place))
    var choices = AlertChoices()
    choices.kinds.insert(.reaction)
    push.choices = { _ in choices }
    #expect(push.state(at: place) == .unsaved)
    #expect(!server.asked.contains { $0.hasPrefix("PATCH ") })
    await push.save(place)
    await eventually { !push.isUnsaved(place) }
    #expect(server.asked.last == "PATCH push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u")
    // Nothing is left to be told of: the server hears that, too, and sends nothing from then on.
    choices.kinds = []
    #expect(push.offer(at: place)?.obstacle == .nothing && push.state(at: place) == .unsaved)
    await push.save(place)
    await eventually { push.state(at: place) == .on }
    let preferences = server.bodies["PATCH push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u"]?["preferences"]
    #expect((preferences as? [String: Any])?["categories"] as? [String] == [])
  }

  /// It has nothing but messages: the page waits for the yes that makes it of use, and then it can be turned on.
  @Test func aServerOfMessagesAloneCanBeTurnedOn() async {
    server.preferences = ["categories": ["dm"]]
    let (push, place) = (opened(), place(found, first))
    await push.read(found)
    #expect(push.offer(at: place)?.needsYes == true && push.state(at: place) == .off)
    push.choices = { _ in
      var choices = AlertChoices()
      choices.kinds.insert(.message)
      return choices
    }
    push.agree(to: .message, true, at: place)
    await turnOn(place, push)
    let sent = server.bodies["POST push.example.com/v1/subscriptions"]?["preferences"] as? [String: Any]
    #expect(sent?["categories"] as? [String] == ["dm"] && push.state(at: place) == .on)
  }

  /// A server that is being started again is still one. What it said before holds, and so does what it does not know yet.
  @Test func aServerInTroubleForAMomentKeepsItsPage() async {
    let (push, place) = (opened(), place(found, first))
    await turnOn(place, push)
    var choices = AlertChoices()
    choices.kinds.insert(.reaction)
    push.choices = { _ in choices }
    for server in [found, suggested] {
      self.server.instead["GET \(server.name)/.well-known/nostr-push.json"] = PushAnswer(status: 503, body: Data())
      await push.read(server)
    }
    #expect(push.state(at: place) == .unsaved && push.offer(at: place) != nil)
    #expect(push.pages[suggested] == .silent)
  }

  /// Another way was chosen: no server goes on.
  @Test func theOtherWayEndsThem() async {
    backend.push = server.parts()
    let alerts = Alerts(backend: backend, center: center, isInFront: { false }, now: { 1_800_000_000 })
    server.phone = { alerts.push }
    await alerts.choose(.push)
    #expect(alerts.way == .push && alerts.way.looks)
    alerts.push.sign = { _, draft throws(WriteProblem) in
      do { return try FixtureData.writerKey.sign(draft) } catch { throw .notSigned }
    }
    await turnOn(place(found, first), alerts.push)
    await alerts.choose(.wake)
    await eventually { server.records.records().isEmpty }
    #expect(server.asked.contains("DELETE push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u"))
  }

  /// "Notify me about this account" is off: its servers stop at once, with no tap and no signature, and the other
  /// account's goes on.
  @Test func anAccountThatIsSwitchedOffIsSilentAtItsServers() async {
    backend.push = server.parts()
    let alerts = Alerts(backend: backend, center: center, isInFront: { false }, now: { 1_800_000_000 })
    let push = alerts.push
    server.phone = { push }
    await alerts.choose(.push)
    push.sign = { account, draft throws(WriteProblem) in
      let key = account == FixtureData.writerKey.publicKey ? FixtureData.writerKey : FixtureSigner.own
      do { return try key.sign(draft) } catch { throw .notSigned }
    }
    for account in [first, second] { await turnOn(place(found, account), push) }
    push.sign = nil
    alerts.change(first) { $0.isOn = false }
    #expect(push.used(by: first).isEmpty && push.used(by: second) == [found])
    await eventually { server.records.records().first?.leaving.isEmpty == true }
    #expect(server.asked.contains("DELETE push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u"))
    #expect(push.offer(at: place(found, first))?.obstacle != nil && push.state(at: place(found, first)) == .off)
    // Its page can still be found.
    #expect(push.offered(to: first).contains { $0.server == found })
  }

  /// At a launch: what an earlier installation left in the Keychain is ended, and so are accounts that are not here any
  /// more.
  @Test func aLaunchForgetsWhoIsNotHere() async {
    let push = opened()
    await turnOn(place(found, first), push)
    await turnOn(place(found, second), push)
    server.records.forgetOthers(than: [second])
    #expect(server.records.records().map { $0.isOn(for: first) } == [false])
    #expect(server.records.records().map { $0.isOn(for: second) } == [true])
    server.records.forgetOthers(than: [])
    #expect(server.records.records().first?.registrations.isEmpty == true)
    let next = opened()
    await next.keepUp(mends: true)
    #expect(server.asked.count { $0 == "DELETE push.example.com/v1/subscriptions/c3Vic2NyaXB0aW9u" } >= 1)
    #expect(server.records.records().isEmpty)
  }

  /// A build without push asks nobody and keeps nothing. Its choice may be from one that could.
  @Test func aBuildWithoutPushHasNoSecondWay() async {
    backend.push = .none
    backend.preferences.set(AlertWay.push.rawValue, forKey: AppPreferences.Name.alertWay.rawValue)
    let alerts = Alerts(backend: backend, center: center, isInFront: { false }, now: { 1_800_000_000 })
    #expect(alerts.way == .wake && alerts.push.build == nil)
    await alerts.look()
    #expect(alerts.way == .wake)
    await alerts.push.look(for: first)
    #expect(alerts.push.offered(to: first).isEmpty && alerts.push.readRelays.isEmpty)
  }

  /// Only the account shown has its signer asked; the key of another one on this phone signs at once.
  @Test func anotherAccountSignsWithItsKey() async throws {
    let app = AppModel(backend: backend)
    await app.launch()
    await app.refreshAccounts()
    let draft = EventDraft(kind: EventDraft.pushRequestKind, content: "", createdAt: 1_800_000_000)
    for account in [first, second] {
      #expect(app.pushSigning(of: account) == .signs)
      #expect(draft.isSigned(as: try await app.sign(draft, for: account), by: account))
    }
    let reader = FixtureData.account
    #expect(app.pushSigning(of: reader) == .never)
    await #expect(throws: WriteProblem.readOnly) { try await app.sign(draft, for: reader) }
  }
}

// MARK: - What the page says

extension PushServersTests {
  /// The account is told of no messages any more: the switch for them is off with that, or the page would ask for what is
  /// on. And what failed before makes room for that, since another try could do nothing.
  @Test func messagesSwitchedOffElsewhereAreOffOnThePageToo() async throws {
    server.preferences = ["categories": ["dm"]]
    let (push, place) = (opened(), place(found, first))
    var choices = AlertChoices()
    choices.kinds.insert(.message)
    push.choices = { _ in choices }
    push.sign = { _, _ throws(WriteProblem) in throw .notSigned }
    await push.read(found)
    push.agree(to: .message, true, at: place)
    #expect(push.isSwitchedOn(.message, at: place))
    await push.turnOn(place)
    await eventually { phase(place, push) == .failed(.signature, .notSigned) }
    #expect(push.shownRun(at: place, for: try #require(push.offer(at: place))) != nil)
    choices.kinds.remove(.message)
    let offer = try #require(push.offer(at: place))
    #expect(offer.needsYes && !push.isSwitchedOn(.message, at: place))
    #expect(push.shownRun(at: place, for: offer) == nil)
  }

  /// It has no room for anybody at the moment, which says nothing about the account.
  @Test func aFullServerSaysToTryAgainLater() async {
    let (push, place) = (opened(), place(found, first))
    await push.read(found)
    server.instead["POST push.example.com/v1/subscriptions"] = PushAnswer(
      status: 503, body: Data(#"{"error":"capacity"}"#.utf8))
    await push.turnOn(place)
    await eventually { push.run(at: place)?.step == nil }
    guard case .failed(let step, let problem) = phase(place, push) else {
      Issue.record("It did not fail")
      return
    }
    #expect(
      problem.line(at: step, unsigned: nil)
        == "The server did not take it. It is full at the moment. Try again later.")
  }
}
