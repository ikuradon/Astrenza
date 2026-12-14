import Foundation
import NostrKit
import Sync
import Testing

@testable import Astrenza

/// The production backend's files, on a temporary directory and its own defaults.
@MainActor
struct LiveAccountBackendTests {
  let directory = URL.temporaryDirectory.appending(path: "accounts-\(UUID().uuidString)", directoryHint: .isDirectory)
  let suite = "LiveAccountBackendTests-\(UUID().uuidString)"
  let looked = FixtureData.key(3)
  let kept = FixtureData.key(4)

  func backend() throws -> LiveAccountBackend {
    LiveAccountBackend(defaults: try #require(UserDefaults(suiteName: suite)), directory: directory)
  }

  func files() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
  }

  func files(of account: PublicKey) -> [String] { files().filter { $0.hasPrefix(account.hex) } }

  func cleanUp() {
    try? FileManager.default.removeItem(at: directory)
    UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
  }

  @Test func theStoreOfALookupNotConfirmedIsDeleted() throws {
    defer { cleanUp() }
    let backend = try backend()
    try backend.save(SyncSettings(), for: looked)
    #expect(files(of: looked) == ["\(looked.hex).sqlite"])
    backend.discardUnconfirmed(looked)
    #expect(files(of: looked).isEmpty)
  }

  @Test func anAccountConfirmedBeforeKeepsItsStore() throws {
    defer { cleanUp() }
    let backend = try backend()
    try backend.save(SyncSettings(), for: kept)
    backend.currentAccount = kept
    backend.currentAccount = nil
    backend.discardUnconfirmed(kept)
    #expect(files(of: kept) == ["\(kept.hex).sqlite"])
    #expect(backend.confirmedAccounts == [kept.hex])
  }

  @Test func theStoresALookupLeftAreDeletedAtTheNextLaunch() throws {
    defer { cleanUp() }
    let first = try backend()
    try first.save(SyncSettings(), for: looked)
    try first.save(SyncSettings(), for: kept)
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
    try backend().save(SyncSettings(), for: looked)
    let values = try URL(filePath: directory.path(percentEncoded: false), directoryHint: .isDirectory)
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  /// R7: the tap on a card's load button reaches the sync's note lookup as tapped, which runs the full plan in mobile
  /// data mode; a lookup the window started does not.
  @Test func aCardsTapReachesTheSyncsNoteLookup() async throws {
    let sync = FakeSync()
    let environment = LiveAccountBackend.resolverEnvironment(for: sync, nip05: FakeNIP05())
    let id = try #require(EventID(hex: String(repeating: "ab", count: 32)))
    _ = await environment.lookUpNotes([id], [:], true)
    _ = await environment.lookUpNotes([id], [:], false)
    #expect(await sync.noteLookups.map(\.tapped) == [true, false])
    #expect(await sync.noteLookups.map(\.ids) == [[id], [id]])
  }
}
