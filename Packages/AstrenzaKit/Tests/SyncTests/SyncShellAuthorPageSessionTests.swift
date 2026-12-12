import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A profile's page fetches on sessions the home sync and a background discovery share (decision 0002, "Profiles" and
/// "Launch from the stored discovery snapshot"): a session closed under a page's request ends it at once, a swap's new
/// role waits for the pages on the relay, and the home sync takes a page's own socket at the cap.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellAuthorPageSessionTests {
  typealias Fix = SyncFixtures
  typealias Shared = SyncShellSharedSessionTests

  static let stranger = TestSigner(label: "shell-page-session-stranger")
  static let relayD = RelayURL("wss://relay-d.example.com")

  /// A stranger whose only write relay is relay D, which never answers: the page's request stays on D's session.
  private static func strangerOnRelayD(_ bed: SyncTestBed) throws {
    bed.network.add(Fix.relay(relayD) { $0.neverAnswer = true })
    let list = stranger.sign(
      createdAt: Fix.now - 4000, kind: 10_002, tags: [["r", relayD.string, "write"]], content: "")
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: list))], from: Fix.own)
  }

  private func startPage(_ bed: SyncTestBed, of author: PublicKey) -> (Task<AuthorPages.Result, Never>, Ended) {
    let ended = Ended()
    let page = Task {
      let result = await bed.sync.fetchAuthorPage(author, until: nil)
      await ended.set()
      return result
    }
    return (page, ended)
  }

  /// The pool ends no request of a session it closes: the shell ends the page's request on it, and the page ends
  /// without the clock moving to its grace or deadline.
  @Test func aSessionClosedUnderAPagesRequestEndsItAtOnce() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    try Self.strangerOnRelayD(bed)
    let (page, ended) = startPage(bed, of: Self.stranger.publicKey)
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    #expect(await bed.sync.sessions[Self.relayD] == .discovery)
    await bed.sync.closeSession(Self.relayD)
    guard await spin(until: { await ended.value }, "the page waited on a request of a closed session") else { return }
    let result = await page.value
    #expect(result.asked == [Self.relayD])
    #expect(result.failure == .noAnswer)
    #expect(await bed.sync.authorPages.fetches.isEmpty)
  }

  /// Three sockets: in mobile data mode the home plan holds two, a stranger's page the third on relay D. Mobile data off
  /// adds the third relay of the plan: the home sync takes the page's socket, and the page ends.
  @Test func theHomeSyncTakesAPagesOwnSocketAtTheCap() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3) {
      $0.mobileDataBudget = 2
      $0.socketCap = 3
    }
    await bed.sync.setMobileData(true)
    await bed.discoverAndStart()
    try Self.strangerOnRelayD(bed)
    let (page, ended) = startPage(bed, of: Self.stranger.publicKey)
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    #expect(await bed.sync.machine?.plan.relays.count == 2)
    #expect(await bed.sync.sessions.count == 3)
    #expect(await bed.sync.sessions[Self.relayD] == .discovery)

    await bed.sync.setMobileData(false)
    await bed.settle()
    let planned = await bed.sync.machine?.plan.relays ?? []
    let sessions = await bed.sync.sessions
    #expect(planned.count == 3)
    for relay in planned { #expect(sessions[relay] != nil, "\(relay.string) got no session at the cap") }
    #expect(sessions[Self.relayD] == nil)
    #expect(sessions.count <= 3)
    guard await spin(until: { await ended.value }, "the page waited on a socket the home sync took") else { return }
    #expect(await page.value.failure == .noAnswer)
  }

  /// A background discovery that ends closes the sessions it held alone, not one a profile's page opened on a relay the
  /// discovery has no use for: the page's request there runs on.
  @Test func anEndingDiscoveryLeavesAPagesSessionOpen() async throws {
    let bed = try await Shared.twoRelaysLaunched(silent: [Fix.bootA])
    try Self.strangerOnRelayD(bed)
    let (_, ended) = startPage(bed, of: Self.stranger.publicKey)
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    #expect(await bed.state.discovery.background != nil, "no background discovery runs under the page")
    let onD = await bed.sync.authorPages.requests(on: Self.relayD)
    #expect(!onD.isEmpty)

    await bed.answerHeld(on: Fix.bootA)
    #expect(await bed.state.discovery.background == nil, "the background discovery did not end")
    #expect(await bed.sync.sessions[Self.relayD] == .discovery, "the discovery closed the page's session")
    #expect(await bed.sync.authorPages.requests(on: Self.relayD) == onD)
    #expect(await !ended.value)
  }

  /// A swap makes relay A one of the account's own read relays while a profile's page asks relay A: its session keeps
  /// its role until the page ended (the page's request there runs on), then it is opened again as an own relay.
  @Test func aSwapsNewRoleWaitsForThePagesOnTheRelay() async throws {
    let bed = try await Shared.twoRelaysLaunched(
      silent: [Fix.bootA],
      changes: [
        Fix.account.sign(
          createdAt: Fix.now - 100, kind: 10_002,
          tags: [["r", Fix.own.string, "read"], ["r", Fix.relayA.string, "read"]], content: "")
      ])
    #expect(await bed.state.discovery.changes == 0, "the swap came before the page")
    Shared.silence([Fix.relayA, Fix.relayB], in: bed)
    let (page, ended) = startPage(bed, of: Fix.authors[0].publicKey)
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    let onA = await bed.sync.authorPages.requests(on: Fix.relayA)
    #expect(!onA.isEmpty, "the page asks no request on relay A")

    await bed.answerHeld(on: Fix.bootA)
    #expect(await bed.state.discovery.changes == 1, "no swap")
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox, "relay A was opened again under the page")
    #expect(await bed.sync.authorPages.requests(on: Fix.relayA) == onA, "the page's request on relay A ended")

    await bed.advance(by: AuthorPages.deadline)
    guard await spin(until: { await ended.value }) else { return }
    _ = await page.value
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == .own, "relay A kept its old role after the page")
    #expect(await bed.sync.machine?.relays[Fix.relayA]?.live != nil, "relay A's live stream did not go out")
  }

  /// A page ends in its caller's task, outside the input queue: the sessions it held are released and the re-roles that
  /// waited for it run as the queue's work, after the work the queue performs then. Here the queue waits on the session
  /// check of relay B's new session (its stream goes out again) while the page's requests end: the page returns, and
  /// relay A keeps its old role until that work is done; then relay A is opened again as an own relay.
  @Test func aPagesEndReRolesItsRelaysAfterTheWorkTheInputQueuePerforms() async throws {
    let bed = try await Shared.twoRelaysLaunched(
      silent: [Fix.bootA],
      changes: [
        Fix.account.sign(
          createdAt: Fix.now - 100, kind: 10_002,
          tags: [["r", Fix.own.string, "read"], ["r", Fix.relayA.string, "read"]], content: "")
      ])
    Shared.silence([Fix.relayA, Fix.relayB], in: bed)
    let (page, ended) = startPage(bed, of: Fix.authors[0].publicKey)
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    await bed.answerHeld(on: Fix.bootA)
    #expect(await bed.state.discovery.changes == 1, "no swap")
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox, "relay A was opened again under the page")

    let gate = Gate()
    await bed.sync.holdSessionChecks { await gate.pass() }
    await bed.sync.closeSession(Fix.relayB)
    let queued = Task { await bed.sync.enqueue(.sync(.sessionReplaced(Fix.relayB))) }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    for relay in [Fix.relayA, Fix.relayB] {
      for id in await bed.sync.authorPages.requests(on: relay) {
        await bed.sync.authorRequestFinished(id, answered: false)
      }
    }
    guard await spin(until: { await ended.value }, "the page's end waited beside the input queue's work") else {
      await gate.release()
      return
    }
    #expect(await page.value.failure == .noAnswer)
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox, "the page's end re-roled relay A beside the queue's work")
    #expect(await bed.sync.pumping)

    await gate.release()
    await queued.value
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == .own, "relay A kept its old role after the page")
    #expect(await bed.sync.sessions[Fix.relayB] == .outbox)
  }
}

private actor Ended {
  private(set) var value = false
  func set() { value = true }
}
