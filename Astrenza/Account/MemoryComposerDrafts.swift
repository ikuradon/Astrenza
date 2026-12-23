#if DEBUG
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
#endif
