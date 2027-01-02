import NostrKit
import Sync
import Testing

@testable import Astrenza

/// Signing in with a private key (docs/spec.md, "Signing in"). The key is the fixture's, which is no one's.
@MainActor @Suite(.hangCap)
struct EntryModelKeyTests {
  nonisolated static let nsec = FixtureData.writerNsec
  nonisolated static let account = FixtureData.writerKey.publicKey

  let backend = FakeBackend()
  let confirmed = EntryModelTests.Confirmed()

  func model() -> EntryModel {
    EntryModel(backend: backend) { [confirmed] in confirmed.sessions.append($0) }
  }

  /// The account of the key is found: its discovery finished.
  func found(_ model: EntryModel) async throws {
    await model.lookUp()
    await (try #require(backend.lastSync)).finishDiscovery()
    await eventually { if case .found = model.status { true } else { false } }
  }

  @Test(arguments: [nsec, "  \(nsec)\n", "nostr:\(nsec)"])
  func aWholeKeyLeavesTheField(entry: String) {
    let model = model()
    model.text = entry
    #expect(model.text.isEmpty)
    #expect(model.credential?.account == Self.account)
    #expect(model.canLookUp && model.opensWriting)
  }

  @Test func aKeyIsSavedOnlyWithTheConfirmation() async throws {
    let model = model()
    model.paste([Self.nsec])
    try await found(model)
    #expect(try backend.keys.hasKey(for: Self.account) == false)
    await model.confirm()
    #expect(try backend.keys.hasKey(for: Self.account))
    #expect(confirmed.sessions.map(\.account) == [Self.account])
    #expect(confirmed.sessions.first?.writer.canWrite == true)
    #expect(model.credential?.account == nil)
  }

  @Test func anotherEntryDropsTheKey() async throws {
    let model = model()
    model.text = Self.nsec
    model.clearCredential()
    #expect(model.credential?.account == nil && !model.canLookUp)

    model.text = Self.nsec
    model.paste([try NIP19Entity.npub(Self.account).bech32()])
    #expect(model.credential?.account == nil)
    try await found(model)
    #expect(!model.opensWriting)
    await model.confirm()
    #expect(try backend.keys.hasKey(for: Self.account) == false)
    #expect(confirmed.sessions.first?.writer.canWrite == false)
  }

  /// It is hidden in the field, never looked up, and refused in words that do not repeat it.
  @Test(arguments: [String(nsec.dropLast(3)) + "qqq", "my key: \(nsec)"])
  func aDamagedKeyIsRefusedWithoutRepeatingIt(damaged: String) async {
    let model = model()
    model.text = damaged
    #expect(model.hidesText && model.credential?.account == nil)
    await model.lookUp()
    #expect(model.status == .failed(.damagedKey))
    #expect(!EntryProblem.damagedKey.message.contains(damaged))
    #expect(backend.syncs.isEmpty)
  }

  /// The secret of a signer's address lets whoever reads it ask the signer. The address stays in the field while its
  /// signer is asked and when that came to nothing, and is looked up like any other.
  @Test func anAddressWithASecretIsHiddenAndStillLookedUp() async {
    let model = model()
    model.text = "bunker://signer?relay=wss%3A%2F%2Frelay.example.com"
    #expect(!model.hidesText, "nothing in it is secret")
    model.text += "&secret=abc"
    #expect(model.hidesText && !model.holdsKey)
    await model.lookUp()
    #expect(model.status == .failed(.bunker(.notAnAddress)) && model.hidesText)
  }

  @Test func anAccountWhoseKeyTheKeychainRefusesStillOpensReadOnly() async throws {
    let keys = LockableKeyStore(locked: true)
    backend.keys = keys
    let model = model()
    model.text = Self.nsec
    try await found(model)
    await model.confirm()
    #expect(model.keyRefused && confirmed.sessions.isEmpty)
    if case .found = model.status {} else { Issue.record("the account is not offered any more") }
    await model.confirm(readOnly: true)
    #expect(confirmed.sessions.map(\.account) == [Self.account])
    #expect(confirmed.sessions.first?.writer.canWrite == false)
    keys.unlock()
    #expect(try keys.hasKey(for: Self.account) == false)
  }

  @Test func anAccountOfThisDeviceOpensWithoutTheKeyTheKeychainRefuses() async throws {
    backend.accounts = [Self.account]
    backend.keys = LockableKeyStore(locked: true)
    var opened: [PublicKey] = []
    let model = EntryModel(backend: backend, openListed: { opened.append($0) }, confirmed: { _ in })
    model.text = Self.nsec
    await model.lookUp()
    await model.confirm()
    #expect(model.keyRefused && opened.isEmpty)
    #expect(model.status == .listed(AccountListEntry(account: Self.account)))
    await model.confirm(readOnly: true)
    #expect(opened == [Self.account])
    #expect(backend.syncs.isEmpty)
  }
}
