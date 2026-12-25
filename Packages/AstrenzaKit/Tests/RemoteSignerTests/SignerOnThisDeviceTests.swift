import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import SignerCore
import Testing

@testable import RemoteSigner

private let here = RelayURL("wss://" + "127.0.0.1:4848")
private let draft = EventDraft(kind: 1, content: "hello", createdAt: 1_700_000_000)

/// Airplane mode.
private struct NoNetwork: NetworkPathSource {
  func statuses() -> AsyncStream<NetworkPathStatus> {
    AsyncStream { $0.yield(NetworkPathStatus(available: false)) }
  }
}

/// A signer that is another app on this device, and the relay too.
@Suite(.hangCap)
struct SignerOnThisDeviceTests {
  @Test func signsWithoutANetworkOnceItsAddressWasEntered() async throws {
    let bed = SignerTestBed([FakeRelayConfig(url: here)], secret: "open-sesame")
    var environment = bed.environment
    environment.paths = NoNetwork()
    let address = try BunkerAddress("bunker://\(own.publicKey.hex)?relay=\(here)&secret=open-sesame")
    let paired = try await SignerPairing(address, environment: environment).pair()
    #expect(paired.connection.relays == [here])
    let signer = RemoteSigner(account: paired.account, connection: paired.connection, environment: environment)
    #expect(draft.isSigned(as: try await signer.sign(draft), by: account.publicKey))
  }

  /// This app is closed behind the signer's, where its user has not decided yet: they are asked once.
  @Test func isAskedOnceWhenTheConnectionComesBackBeforeItAnswered() async throws {
    let bed = SignerTestBed([FakeRelayConfig(url: here)])
    bed.network.change { $0.isSilent = true }
    let signer = bed.signer(on: [here])
    let signed = Task { try await signer.sign(draft) }
    await eventually { bed.network.asked == ["sign_event"] }
    bed.app.setForeground(false)
    for _ in 0..<1000 { await Task.yield() }
    bed.app.expire()
    await eventually { bed.network.connected.isEmpty }
    bed.network.change { $0.isSilent = false }
    bed.app.setForeground(true)
    #expect(draft.isSigned(as: try await signed.value, by: account.publicKey))
    #expect(bed.network.asked.count == 2 && Set(bed.network.signer.asked.map(\.event)).count == 1)
  }

  /// The user is told to open it, and does: it is found before the request ends, however long it was away.
  @Test func isFoundSoonAfterItRunsAgain() async throws {
    let bed = SignerTestBed([FakeRelayConfig(url: here)])
    bed.network.setDown(here, true)
    let signer = bed.signer(on: [here])
    let early = Task { try await signer.sign(draft) }
    while bed.network.openings < 10 {
      if let next = bed.host.nextDeadline { await bed.host.advance(to: next) }
      await Task.yield()
    }
    await #expect(throws: SignerFailure.notRunning) { try await early.value }
    // The last try failed, and the wait for the next one began.
    await eventually { bed.host.nextDeadline != nil }
    let signed = Task { try await signer.sign(draft) }
    await eventually { bed.app.hasBackgroundTime }
    bed.network.setDown(here, false)
    await bed.host.advance(by: .seconds(3))
    try #require(bed.network.openings == 11)
    #expect(draft.isSigned(as: try await signed.value, by: account.publicKey))
  }

  /// Its address on this device is the user's word, and the only way to it without a network. A signer adds none.
  @Test func keepsItsAddressHereWhenItNamesItsRelays() async throws {
    let bed = SignerTestBed([here, one, two].map { FakeRelayConfig(url: $0) })
    bed.network.change { $0.relays = [here.string, "wss://" + "localhost:4849", two.string] }
    let signer = bed.signer(on: [here, one])
    await signer.check()
    var events = signer.events.makeAsyncIterator()
    #expect(await events.next() == .condition(.answers))
    try #require(await events.next() == .relays([here, two]))
    await eventually { bed.network.listening == [here, two] }
  }
}
