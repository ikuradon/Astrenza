import AccountKeys
import NostrTestSupport
import RelayCore
import SignerCore
import Testing

struct SignerConnectionStoreTests {
  @Test func keepsWhatIsNeededToAskTheSignerAgainAndForgetsIt() throws {
    let account = TestSigner(label: "keys-alice").publicKey
    let client = TestSigner(label: "keys-client").accountKey
    let signer = TestSigner(label: "keys-signer").publicKey
    let store = InMemorySignerConnectionStore()
    #expect(store.connection(for: account) == nil)
    let relays = [RelayURL("wss://relay.example.com/one")]
    store.save(SignerConnection(clientKey: client, signer: signer, relays: relays), for: account)
    let kept = try #require(store.connection(for: account))
    #expect(kept.clientKey.publicKey == client.publicKey && kept.signer == signer && kept.relays == relays)
    #expect(store.connection(for: signer) == nil)
    store.remove(for: account)
    #expect(store.connection(for: account) == nil)
  }
}
