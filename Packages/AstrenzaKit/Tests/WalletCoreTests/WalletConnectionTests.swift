import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing
import WalletTestSupport

@testable import WalletCore

struct WalletConnectionTests {
  private let wallet = FakeWallet(own: TestSigner(label: "wallet-own"), client: TestSigner(label: "wallet-client"))

  @Test func readsTheAddressOfAWallet() throws {
    let connection = try WalletConnection(
      " "
        + wallet.address(on: [
          "wss%3A%2F%2F127.0.0.1", "wss%3A%2F%2Frelay.example.com%2Fone", "ws://relay.example.com",
          "wss%3A%2F%2F10.0.0.1",
        ])
        + "&lud16=zoe@example.com\n")
    #expect(connection.wallet == wallet.own.publicKey && connection.clientKey.publicKey == wallet.client.publicKey)
    // Only what is encrypted and public.
    #expect(connection.relays.map(\.string) == ["wss://relay.example.com/one"])
  }

  @Test func refusesWhatIsNoneWithoutRepeatingIt() {
    let whole = wallet.address(on: ["wss://relay.example.com"])
    for text in [
      "", "nostrconnect://x", whole.replacingOccurrences(of: "secret=", with: "secret=x"),
      String(whole.prefix(80)), whole + "&secret=" + String(repeating: "1", count: 64),
    ] {
      #expect(throws: WalletConnection.Refusal.notAnAddress) { try WalletConnection(text) }
    }
    #expect(throws: WalletConnection.Refusal.noRelay) {
      try WalletConnection(wallet.address(on: ["ws://relay.example.com"]))
    }
  }

  /// The secret can spend money: no print, dump or error of the app holds it.
  @Test func saysNothingOfItsSecret() throws {
    let connection = try WalletConnection(wallet.address(on: ["wss://relay.example.com"]))
    var dumped = ""
    dump(connection, to: &dumped)
    dump(WalletMachine(connection), to: &dumped)
    dumped += "\(connection)" + String(reflecting: connection)
    #expect(!dumped.contains(Hex.encode(wallet.client.accountKey.bytes)))
    let kept = try #require(WalletConnection(stored: connection.stored))
    #expect(kept.wallet == connection.wallet && kept.clientKey.publicKey == connection.clientKey.publicKey)
  }
}
