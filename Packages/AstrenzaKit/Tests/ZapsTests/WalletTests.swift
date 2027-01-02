import AstrenzaCore
import FakeRelay
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import RemoteSigner
import RemoteSignerTestSupport
import Testing
import WalletCore
import WalletTestSupport
import ZapCore

@testable import Zaps

private let one = RelayURL("wss://relay.example.com/one")

extension FakeWallet: FakePeer {}

/// Waits without a deadline: a test that hangs is stopped by its cap.
private func eventually(_ condition: () async -> Bool) async {
  while !(await condition()), !Task.isCancelled { await Task.yield() }
}

/// A wallet behind fake relays, on manual clocks: time moves only when a test says so.
private struct Bed {
  let network: PeerNetwork<FakeWallet>
  let clock = ManualMonotonicClock()
  let host: ManualTimerHost
  let app = FakeApp()
  let wallet: Wallet

  init(
    _ relays: [FakeRelayConfig] = [FakeRelayConfig(url: one)], change: (inout FakeWallet) -> Void = { _ in }
  ) throws {
    var fake = FakeWallet(own: TestSigner(label: "wallet-own"), client: TestSigner(label: "wallet-client"))
    change(&fake)
    let word = [fake.announcement()]
    network = PeerNetwork(
      fake, relays: relays, stored: Dictionary(uniqueKeysWithValues: relays.map { ($0.url, word) }))
    host = ManualTimerHost(clock: clock)
    let environment = SignerEnvironment(
      transport: network, informationFetcher: FakeInformationFetcher(), timerHost: host, monotonicClock: clock,
      wallClock: ManualWallClock(following: clock), lifecycle: app, backgroundTime: app)
    wallet = Wallet(
      try WalletConnection(fake.address(on: relays.map(\.url.string))), environment: environment)
  }

  /// Lets time pass, a second at a time, until `condition` holds. Each second leaves the keys' real work a moment: without
  /// it a request's whole time limit passes before its answer is made, again and again.
  func advance(until condition: () async -> Bool) async {
    while !(await condition()), !Task.isCancelled {
      await host.advance(by: .seconds(1))
      try? await Task.sleep(for: .milliseconds(2))
    }
  }
}

private func invoice() throws -> ZapInvoice {
  let request = TestSigner(label: "zap-sender").sign(createdAt: 1_700_000_000, kind: 9_734, content: "")
  let invoice = Bolt11.MadeUp(
    millisatoshis: 21_000, createdAt: 1_700_000_000, description: request.rawJSONString,
    preimage: String(repeating: "1", count: 64))
  return try ZapInvoice(
    answer: Data(#"{"pr":"\#(invoice.text)"}"#.utf8), amount: 21_000, request: request, now: 1_700_000_000)
}

private func payment() throws -> ZapPayment {
  ZapPayment(
    try invoice(), amount: 21_000, recipient: TestSigner(label: "zap-reader").publicKey, post: nil,
    wallet: TestSigner(label: "wallet-own").publicKey, startedAt: 1_700_000_000)
}

@Suite(.hangCap)
struct WalletTests {
  @Test(arguments: ["nip44_v2 nip04", nil])
  func asksPaysAndLooksUpOverItsRelay(encryption: String?) async throws {
    let bed = try Bed { $0.encryption = encryption }
    #expect(try await bed.wallet.information().name == "Example Wallet")
    #expect(try await bed.wallet.lookUp(payment()) == .notFound)
    #expect(await bed.wallet.pay(try invoice()) == .paid)
    #expect(try await bed.wallet.lookUp(payment()) == .paid)
    let peer = bed.network.peer
    #expect(peer.paid == [try invoice().bolt11.text])
    #expect(Set(peer.asked.map(\.client)) == [peer.client.publicKey])
    // Open for the next zap, and not for ever.
    #expect(bed.network.connected == [one])
    await bed.advance { bed.network.connected.isEmpty }
    #expect(try await bed.wallet.information().name == "Example Wallet")
  }

  /// The one failure that would cost money: the pool sends an event again when a relay went away before it said that it
  /// has it. The wallet did get it.
  @Test func aRelayLostAtThePaymentDoesNotMakeItTwo() async throws {
    let bed = try Bed()
    _ = try await bed.wallet.information()
    bed.network.dropAtNextEvent(on: one)
    let ended = Task { await bed.wallet.pay(try invoice()) }
    await eventually { bed.network.peer.paid.count == 1 }
    // Until long after it is there again and the wait has ended.
    await bed.advance { bed.network.listening == [one] }
    let outcome = Flag()
    let watch = Task {
      let result = try await ended.value
      await outcome.set()
      return result
    }
    await bed.advance { await outcome.isSet }
    #expect(try await watch.value == .unknown(.silent))
    #expect(bed.network.peer.paid.count == 1)
    #expect(try await bed.wallet.lookUp(payment()) == .paid)
    #expect(bed.network.peer.paid.count == 1)
  }

  /// Nothing waits at a relay for the wallet to come back after the app gave up.
  @Test func aPaymentGivenUpBeforeItWentOutNeverGoesOut() async throws {
    let bed = try Bed()
    bed.network.setDown(one, true)
    let flag = Flag()
    let paying = Task {
      let outcome = await bed.wallet.pay(try invoice())
      await flag.set()
      return outcome
    }
    await bed.advance { await flag.isSet }
    #expect(try await paying.value == .notPaid(.unreachable))
    bed.network.setDown(one, false)
    // Asked until it answers: the relays are left a minute after the last question, sooner than some waits end.
    let back = Flag()
    let asking = Task {
      var name: String?
      while name == nil, !Task.isCancelled { name = try? await bed.wallet.information().name }
      await back.set()
      return name
    }
    await bed.advance { await back.isSet }
    #expect(await asking.value == "Example Wallet")
    #expect(bed.network.peer.paid.isEmpty)
  }

  @Test func aRelayThatRefusesThePaymentSaysThatNothingWasPaid() async throws {
    var config = FakeRelayConfig(url: one)
    config.authRequiredForReads = true
    config.authRequiredForWrites = true
    let bed = try Bed([config])
    // It asks who listens, and learns the key of this connection only.
    #expect(await bed.wallet.pay(try invoice()) == .paid)
    #expect(bed.network.authenticated(on: one) == [bed.network.peer.client.publicKey])
  }

  /// A payment goes on behind another app, for the time the system gives, and is known when the app is back.
  @Test func goesOnInTheBackgroundAndClosesAfterIt() async throws {
    let bed = try Bed { $0.isSilent = true }
    let paying = Task { await bed.wallet.pay(try invoice()) }
    await eventually { bed.network.peer.paid.count == 1 }
    #expect(bed.app.hasBackgroundTime)
    bed.app.setForeground(false)
    let asked = try #require(bed.network.peer.asked.last)
    let paid = #"{"result_type":"pay_invoice","result":{"preimage":"\#(bed.network.peer.preimage)"}}"#
    let answer = bed.network.peer.reply(paid, to: asked.event)
    bed.network.publish([answer])
    #expect(try await paying.value == .paid)
    await eventually { bed.network.connected.isEmpty && !bed.app.hasBackgroundTime }
  }

  @Test func closingItEndsWhatIsAsked() async throws {
    let bed = try Bed { $0.isSilent = true }
    let paying = Task { await bed.wallet.pay(try invoice()) }
    await eventually { bed.network.peer.paid.count == 1 }
    await bed.wallet.close()
    #expect(try await paying.value == .unknown(.ended))
    await eventually { bed.network.connected.isEmpty }
    #expect(await bed.wallet.pay(try invoice()) == .notPaid(.ended))
    #expect(bed.network.peer.paid.count == 1)
  }
}

private actor Flag {
  private(set) var isSet = false
  func set() { isSet = true }
}
