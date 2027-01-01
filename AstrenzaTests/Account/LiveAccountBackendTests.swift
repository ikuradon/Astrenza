import AccountKeys
import Foundation
import MediaServerCore
import NostrKit
import Sync
import Testing
import WalletCore

@testable import Astrenza

/// The production backend's files, on a temporary directory and its own defaults.
@MainActor
struct LiveAccountBackendTests {
  let directory = URL.temporaryDirectory.appending(path: "accounts-\(UUID().uuidString)", directoryHint: .isDirectory)
  let caches = URL.temporaryDirectory.appending(path: "caches-\(UUID().uuidString)", directoryHint: .isDirectory)
  let suite = "LiveAccountBackendTests-\(UUID().uuidString)"
  let looked = FixtureData.key(3)
  let kept = FixtureData.key(4)

  let keys = LockableKeyStore(locked: false)
  let wallets = InMemoryWalletConnectionStore()
  let vaults = InMemoryVaultStore()
  let mediaServer = FixtureMediaServer(.open)

  func backend() throws -> LiveAccountBackend {
    LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: suite)), directory: directory, caches: caches, keys: keys,
      wallets: wallets, vaults: vaults, mediaServers: mediaServer.parts)
  }

  func files() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
  }

  func files(of account: PublicKey) -> [String] { files().filter { $0.hasPrefix(account.hex) } }

  func cleanUp() {
    for folder in [directory, caches] { try? FileManager.default.removeItem(at: folder) }
    UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
  }

  @Test func theStoreOfALookupNotConfirmedIsDeleted() throws {
    defer { cleanUp() }
    let backend = try backend()
    _ = try backend.makeSync(account: looked, settings: SyncSettings())
    #expect(files(of: looked) == ["\(looked.hex).sqlite"])
    backend.discardUnconfirmed(looked)
    #expect(files(of: looked).isEmpty)
  }

  /// The key of what was decrypted goes with the account: a copy of its files would stay closed.
  @Test func removingAnAccountForgetsItsVault() throws {
    defer { cleanUp() }
    let backend = try backend()
    backend.currentAccount = kept
    _ = try backend.messageBox(for: kept)
    let sealed = try vaults.vault(for: kept).seal(Data("text".utf8), as: "name")
    #expect(vaults.vault(for: kept).open(sealed, as: "name") != nil)
    #expect(vaults.vault(for: kept).open(sealed, as: "another") == nil)
    try backend.removeAccount(kept)
    #expect(vaults.vault(for: kept).open(sealed, as: "name") == nil)
  }

  @Test func anAccountConfirmedBeforeKeepsItsStore() throws {
    defer { cleanUp() }
    let backend = try backend()
    backend.currentAccount = kept
    try backend.save(SyncSettings(), for: kept)
    backend.currentAccount = nil
    backend.discardUnconfirmed(kept)
    #expect(files(of: kept) == ["\(kept.hex).sqlite"])
    #expect(backend.accounts == [kept])
  }

  @Test func theStoresALookupLeftAreDeletedAtTheNextLaunch() throws {
    defer { cleanUp() }
    let first = try backend()
    for account in [looked, kept] { _ = try first.makeSync(account: account, settings: SyncSettings()) }
    first.currentAccount = kept
    let other = directory.appending(path: "notes.txt", directoryHint: .notDirectory)
    try Data("synthetic".utf8).write(to: other)
    let journal = directory.appending(path: "\(looked.hex).sqlite-journal", directoryHint: .notDirectory)
    try Data().write(to: journal)

    _ = try backend()
    #expect(files() == ["\(kept.hex).sqlite", "notes.txt"].sorted())
  }

  @Test func theAccountsDirectoryIsKeptOutOfBackups() throws {
    defer { cleanUp() }
    _ = try backend().makeSync(account: looked, settings: SyncSettings())
    let values = try URL(filePath: directory.path(percentEncoded: false), directoryHint: .isDirectory)
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  /// The wallet goes with the account, not with its private key; what is kept of zaps survives a launch and goes too.
  @Test func anAccountTakesItsWalletAlong() throws {
    defer { cleanUp() }
    let first = try backend()
    first.currentAccount = kept
    try wallets.save(WalletConnection(FixtureWallet.address), for: kept)
    try ZapBook(records: first.records(for: kept), account: kept).save(limit: 100)
    try first.forgetCredentials(of: kept)
    #expect(wallets.connection(for: kept) != nil)

    let next = try backend()
    #expect(try ZapBook(records: next.records(for: kept), account: kept).limit() == 100)
    try next.removeAccount(kept)
    #expect(wallets.connection(for: kept) == nil && files(of: kept).isEmpty)
    #expect(throws: AccountNotListed.self) { try next.records(for: kept) }
  }

  /// So does the sign-in with its preview server.
  @Test func anAccountTakesItsPictureServerAlong() throws {
    defer { cleanUp() }
    let first = try backend()
    first.currentAccount = kept
    var settings = MediaServerSettings()
    settings.server = FixtureMediaServer.address
    try first.save(settings, for: kept)
    let phone = first.pictureRoute(for: kept, network: .wifi).phone
    try first.forgetCredentials(of: kept)

    let next = try backend()
    #expect(phone != nil && next.pictureRoute(for: kept, network: .wifi).phone == phone)
    try next.removeAccount(kept)
    #expect(mediaServer.signIns.signIn(for: kept) == nil)
    #expect(next.pictureRoute(for: kept, network: .wifi).status.server == nil)
  }

  /// R7: the tap on a card's load button reaches the sync's note lookup as tapped, which runs the full plan in mobile
  /// data mode; a lookup the window started does not.
  @Test func aCardsTapReachesTheSyncsNoteLookup() async throws {
    let sync = FakeSync()
    let environment = LiveAccountBackend.resolverEnvironment(for: sync, nip05: FakeNIP05(), pictures: nil)
    let id = PostName.id(try #require(EventID(hex: String(repeating: "ab", count: 32))))
    _ = await environment.lookUpNotes([id], [:], true)
    _ = await environment.lookUpNotes([id], [:], false)
    #expect(await sync.noteLookups.map(\.tapped) == [true, false])
    #expect(await sync.noteLookups.map(\.ids) == [[id], [id]])
  }
}
