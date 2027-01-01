import AlertCore
import Foundation
import NostrKit
import PushCore
import Synchronization

/// The files in which the app and its notification extension leave each other word (decision 0020), in the folder both
/// can open. Each file has one writer, so neither overwrites what the other did, and no lock is held that iOS could end
/// a sleeping app for. They are written whole and moved into place, can be read from the first unlock on, as a push
/// comes to a locked phone, and are in no backup.
public struct PushFolder: Sendable {
  private enum File: String, CaseIterable {
    /// Written by the app.
    case names = "names.json"
    case told = "told.json"
    /// Written by the extension.
    case pushed = "pushed.json"
  }

  private let directory: URL

  public init(_ directory: URL) { self.directory = directory }

  /// In the app group of this name; nil when this build is in none.
  public init?(group: String?) {
    guard let group, let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
      return nil
    }
    self.init(shared.appending(path: "Notifications", directoryHint: .isDirectory))
  }

  public func names() -> PushNames { read(.names) ?? PushNames() }
  public func told() -> AppAlertLog { read(.told) ?? AppAlertLog() }
  public func pushed() -> PushLog { read(.pushed) ?? PushLog() }

  // What could not be written is missing the next time, and nobody could do anything about it.
  public func save(_ names: PushNames) { write(names, to: .names) }
  public func save(_ told: AppAlertLog) { write(told, to: .told) }
  public func save(_ pushed: PushLog) { write(pushed, to: .pushed) }

  /// In the app: a look told of these.
  public func note(told entries: [AlertLog.Entry]) { change { for entry in entries { $0.told.note(entry) } } }

  /// In the app: this came by push and was not shown, as the app was in front.
  public func note(hidden entry: AlertLog.Entry) { change { $0.hidden.note(entry) } }

  private func change(_ change: (inout AppAlertLog) -> Void) {
    var told = told()
    change(&told)
    save(told)
  }

  /// In the app: nothing of accounts that are not on this device any more.
  public func keepOnly(_ accounts: [PublicKey]) {
    guard !accounts.isEmpty else { return clear() }
    var (names, told) = (names(), told())
    names.keepOnly(accounts)
    told.keepOnly(accounts)
    if names != self.names() { save(names) }
    if told != self.told() { save(told) }
    // The one file of the extension the app touches, and only to take it away whole.
    guard !pushed().shown.entries.allSatisfy({ accounts.contains($0.account) }) else { return }
    try? FileManager.default.removeItem(at: url(.pushed))
  }

  /// In the extension: reads a push, and notes what it told of before it is shown.
  ///
  /// `body`: as it came; `records`: of the servers that may have sent it.
  public func open(_ body: String?, with records: [PushRecord], at now: Int64) -> PushCard {
    // iOS hands over several at once, each in a thread of its own.
    Self.opening.withLock { _ in
      var log = pushed()
      let card = PushReader(records: records, names: names(), told: told(), shown: log.shown, now: now).card(for: body)
      if card.shown != nil || card.code != nil {
        log.note(card, at: now)
        save(log)
      }
      return card
    }
  }

  private static let opening = Mutex(())

  /// No account is registered at a push server any more.
  public func clear() {
    for file in File.allCases { try? FileManager.default.removeItem(at: url(file)) }
  }

  private func url(_ file: File) -> URL { directory.appending(path: file.rawValue, directoryHint: .notDirectory) }

  private func read<Content: Decodable>(_ file: File) -> Content? {
    (try? Data(contentsOf: url(file))).flatMap { try? JSONDecoder().decode(Content.self, from: $0) }
  }

  private func write(_ content: some Encodable, to file: File) {
    guard let data = try? JSONEncoder().encode(content) else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var excluded = URLResourceValues()
    excluded.isExcludedFromBackup = true
    var folder = directory
    try? folder.setResourceValues(excluded)
    try? data.write(to: url(file), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
