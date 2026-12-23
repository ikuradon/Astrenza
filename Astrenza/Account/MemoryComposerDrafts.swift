#if DEBUG
  import Foundation
  import NostrKit
  import Store
  import Synchronization

  /// Drafts in memory, for the fixture account and the tests.
  final class MemoryComposerDrafts: ComposerDrafts {
    private let texts = Mutex<[DraftPlace: String]>([:])

    func saveDraft(_ text: String, at place: DraftPlace, account: PublicKey) {
      texts.withLock { $0[place] = text.isEmpty ? nil : text }
    }

    func draft(at place: DraftPlace, account: PublicKey) -> String? { texts.withLock { $0[place] } }

    func removeDraft(at place: DraftPlace, account: PublicKey) { texts.withLock { $0[place] = nil } }
  }

  /// The mutes of one account in memory, for the fixture account and the tests.
  final class MemoryDeviceMutes: DeviceMutes {
    private let items = Mutex<Data?>(nil)

    func muteItems(of account: PublicKey) -> Data? { items.withLock { $0 } }
    func saveMuteItems(_ items: Data, of account: PublicKey) { self.items.withLock { $0 = items } }
  }
#endif
