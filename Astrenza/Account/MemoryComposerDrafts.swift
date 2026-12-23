#if DEBUG
  import Foundation
  import NostrKit
  import Store
  import Synchronization

  /// Drafts in memory, for the fixture accounts and the tests.
  final class MemoryComposerDrafts: ComposerDrafts {
    private let texts = Mutex<[PublicKey: [DraftPlace: String]]>([:])

    func saveDraft(_ text: String, at place: DraftPlace, account: PublicKey) {
      texts.withLock { $0[account, default: [:]][place] = text.isEmpty ? nil : text }
    }

    func draft(at place: DraftPlace, account: PublicKey) -> String? { texts.withLock { $0[account]?[place] } }

    func removeDraft(at place: DraftPlace, account: PublicKey) { texts.withLock { $0[account]?[place] = nil } }

    func count(of account: PublicKey) -> Int { texts.withLock { $0[account]?.count ?? 0 } }

    func removeAll(of account: PublicKey) { texts.withLock { $0[account] = nil } }
  }

  /// The accounts' mutes in memory, for the fixture accounts and the tests.
  final class MemoryDeviceMutes: DeviceMutes {
    private let items = Mutex<[PublicKey: Data]>([:])

    func muteItems(of account: PublicKey) -> Data? { items.withLock { $0[account] } }
    func saveMuteItems(_ items: Data, of account: PublicKey) { self.items.withLock { $0[account] = items } }
    func removeAll(of account: PublicKey) { items.withLock { $0[account] = nil } }
  }
#endif
