import AccountKeys
import NostrCrypto
import NostrTestSupport
import Testing

private let alice = TestSigner(label: "keys-alice")
private let bob = TestSigner(label: "keys-bob")
private let draft = EventDraft(kind: 1, content: "hello", createdAt: 1_700_000_000)

struct InMemoryAccountKeyStoreTests {
  @Test func signsOnlyForTheAccountWhoseKeyIsKeptAndUntilItIsRemoved() async throws {
    let store = InMemoryAccountKeyStore()
    #expect(!store.hasKey(for: alice.publicKey) && store.signer(for: alice.publicKey) == nil)
    try store.save(alice.accountKey, for: alice.publicKey)
    let signer = try #require(store.signer(for: alice.publicKey))
    #expect(draft.isSigned(as: try await signer.sign(draft), by: alice.publicKey))
    #expect(!store.hasKey(for: bob.publicKey))
    store.remove(for: alice.publicKey)
    #expect(!store.hasKey(for: alice.publicKey))
    await #expect(throws: AccountKeyError.noKey) { try await signer.sign(draft) }
  }

  @Test func decryptsOnlyWhatTheAccountEncryptedToItselfAndUntilItsKeyIsRemoved() async throws {
    let store = InMemoryAccountKeyStore()
    try store.save(alice.accountKey, for: alice.publicKey)
    let signer = try #require(store.signer(for: alice.publicKey))
    let list = try alice.encryptedToSelf("[]")
    #expect(try await signer.decryptOwn(list) == "[]")
    let foreign = try bob.encryptedToSelf("[]")
    await #expect(throws: DecryptionError.invalidMAC) { try await signer.decryptOwn(foreign) }
    store.remove(for: alice.publicKey)
    await #expect(throws: AccountKeyError.noKey) { try await signer.decryptOwn(list) }
  }

  @Test func refusesTheKeyOfAnotherAccount() {
    let store = InMemoryAccountKeyStore()
    #expect(throws: AccountKeyError.wrongAccount) { try store.save(bob.accountKey, for: alice.publicKey) }
    #expect(!store.hasKey(for: alice.publicKey) && !store.hasKey(for: bob.publicKey))
  }
}
