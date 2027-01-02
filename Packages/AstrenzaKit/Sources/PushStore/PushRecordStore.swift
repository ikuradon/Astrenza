import Foundation
import PushCore
import Synchronization

/// Why the records could not be read or kept: the Keychain's own number.
public struct PushStoreError: Error, Hashable, Sendable {
  public let status: Int32
}

/// Where the records of the push servers are kept, one for each server (docs/decisions/0006-keys-and-signing.md, "The
/// keys of push servers"). The app alone writes them. The notification extension reads them, and nothing else that is a
/// secret: an account's own key is in a group it has no part in.
public protocol PushRecordStore: Sendable {
  func records() throws(PushStoreError) -> [PushRecord]
  /// In place of the one of the same server.
  func save(_ record: PushRecord) throws(PushStoreError)
  func remove(_ server: PushOrigin) throws(PushStoreError)
  func removeAll() throws(PushStoreError)
}

/// In memory only, for tests and the synthetic accounts.
public final class InMemoryPushRecordStore: PushRecordStore {
  private let kept = Mutex<[PushOrigin: Data]>([:])

  public init() {}

  public func records() -> [PushRecord] {
    kept.withLock { $0.values.compactMap(PushRecord.init(stored:)) }.sorted { $0.server < $1.server }
  }

  public func save(_ record: PushRecord) { kept.withLock { $0[record.server] = record.stored } }

  public func remove(_ server: PushOrigin) { kept.withLock { $0[server] = nil } }

  public func removeAll() { kept.withLock { $0 = [:] } }
}
