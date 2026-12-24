import AccountKeys
import Foundation
import MediaServerCore
import NostrCrypto
import NostrTestSupport
import Testing

struct MediaServerSignInStoreTests {
  /// The key and the grant come back as they were, so that a launch needs no new signature.
  @Test func keepsASignInPerAccountAndForgetsIt() throws {
    let account = TestSigner(label: "keys-alice")
    let other = TestSigner(label: "keys-bob").publicKey
    let new = MediaServerSignIn(server: try #require(MediaServerAddress("media.example.com:8443")))
    let grant = try account.accountKey.sign(new.grantDraft(now: 1_798_095_600))
    let signIn = try #require(new.with(grant: grant, of: account.publicKey))
    let store = InMemoryMediaServerSignInStore()
    store.save(new, for: account.publicKey)
    store.save(signIn, for: account.publicKey)
    let kept = try #require(store.signIn(for: account.publicKey))
    #expect(kept.server == new.server && kept.phone == new.phone && kept.grant == grant)
    #expect(store.signIn(for: other) == nil)
    store.remove(for: account.publicKey)
    #expect(store.signIn(for: account.publicKey) == nil)
  }
}
