import NostrKit
import NostrTestSupport
import Sync
import Testing
import TimelineSources

@testable import Astrenza

/// The settings' private key, and the key a locked device could not give at launch.
@MainActor
struct PrivateKeyModelTests {
  nonisolated static let account = FixtureData.writerKey.publicKey

  let backend = FakeBackend()
  let sync = FakeSync()

  func writer(for account: PublicKey = account) async -> AccountWriter {
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    await writer.attach(sync)
    return writer
  }

  @Test func aReadOnlyAccountGetsItsKeyAndGivesItUpAgain() async throws {
    let writer = await writer()
    let model = PrivateKeyModel(writer: writer)
    model.entry = " nostr:\(FixtureData.writerNsec) "
    await model.add()
    #expect(model.entry.isEmpty && model.problem == nil)
    #expect(writer.canWrite)
    #expect(await sync.signingAccount == Self.account)
    await model.remove()
    #expect(!writer.canWrite)
    #expect(await sync.signingAccount == nil)
    #expect(try backend.keys.hasKey(for: Self.account) == false)
  }

  @Test func aKeyOfAnotherAccountIsRefused() async throws {
    let other = TestSigner(label: "another account").publicKey
    let writer = await writer(for: other)
    let model = PrivateKeyModel(writer: writer)
    model.entry = FixtureData.writerNsec
    await model.add()
    #expect(model.problem?.contains("another account") == true)
    #expect(model.problem?.contains("nsec1") == false)
    #expect(model.entry.isEmpty && !writer.canWrite)
    #expect(try backend.keys.hasKey(for: Self.account) == false)
  }

  @Test func aKeyALockedDeviceKeptBackIsThereOnceTheAppIsActive() async throws {
    let keys = LockableKeyStore(locked: true)
    try keys.keep(FixtureData.writerKey)
    backend.keys = keys
    let writer = await writer()
    #expect(!writer.canWrite)
    keys.unlock()
    await writer.appBecameActive()
    #expect(writer.canWrite)
    #expect(await sync.signingAccount == Self.account)
  }
}
