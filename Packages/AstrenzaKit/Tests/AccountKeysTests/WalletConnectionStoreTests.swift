import AccountKeys
import NostrTestSupport
import Testing
import WalletCore

struct WalletConnectionStoreTests {
  @Test func keepsAWalletPerAccountAndForgetsIt() throws {
    let account = TestSigner(label: "keys-alice").publicKey
    let other = TestSigner(label: "keys-bob").publicKey
    let wallet = TestSigner(label: "wallet-own").publicKey
    var connection = try WalletConnection(
      "nostr+walletconnect://\(wallet.hex)?relay=wss://relay.example.com&secret=\(String(repeating: "1", count: 64))")
    connection.name = "Example Wallet"
    let store = InMemoryWalletConnectionStore()
    store.save(connection, for: account)
    let kept = try #require(store.connection(for: account))
    #expect(kept.wallet == wallet && kept.name == "Example Wallet" && kept.relays == connection.relays)
    #expect(store.connection(for: other) == nil)
    store.remove(for: account)
    #expect(store.connection(for: account) == nil)
  }
}
