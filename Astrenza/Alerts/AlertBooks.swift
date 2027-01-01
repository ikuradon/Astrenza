import AlertCore
import Foundation
import NostrKit

/// How notifications come, one choice for the whole app.
enum AlertWay: String, CaseIterable {
  case off
  /// iOS wakes the app now and then, and it asks the relays itself.
  case wake
  /// A push server has Apple deliver them (`PushServers`), and iOS wakes the app all the same, for what none watches.
  case push

  /// The app looks for news by itself.
  var looks: Bool { self != .off }
}

/// What each account keeps of its notifications (`AlertBook`), with its other settings in its own store: it goes with the
/// account. Read and written on the main actor in one go, so that a look and the settings never undo each other's change.
@MainActor
struct AlertBooks {
  let backend: any AccountBackend

  private static let name = "alerts"

  /// Nil while the store cannot be read. One the account did not have yet begins now: what came before it was here is
  /// no news.
  func book(of account: PublicKey, at now: Int64) -> AlertBook? {
    guard let records = try? backend.records(for: account) else { return nil }
    do {
      if let kept = try records.accountSettings(name: Self.name, account: account) {
        return try JSONDecoder().decode(AlertBook.self, from: kept)
      }
    } catch { return nil }
    return change(account, at: now) { $0.choose($0.choices, at: now) }
  }

  /// The book as it is kept from now on; nil when the store did not take it.
  @discardableResult
  func change(_ account: PublicKey, at now: Int64, _ change: (inout AlertBook) -> Void) -> AlertBook? {
    guard let records = try? backend.records(for: account) else { return nil }
    do {
      let kept = try records.accountSettings(name: Self.name, account: account)
      var book = try kept.map { try JSONDecoder().decode(AlertBook.self, from: $0) } ?? AlertBook()
      if kept == nil { book.choose(book.choices, at: now) }
      change(&book)
      try records.saveAccountSettings(try JSONEncoder().encode(book), name: Self.name, account: account)
      return book
    } catch { return nil }
  }
}
