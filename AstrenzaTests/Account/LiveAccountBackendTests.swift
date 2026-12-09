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
}
