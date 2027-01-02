#if DEBUG
  import Compose
  import Foundation
  import NostrKit
  import RelayCore
  import Store
  import StoreCore
  import SyncCore
  import Synchronization
  import TimelineSources

  /// Drafts in memory, for the fixture accounts and the tests.
  final class MemoryComposerDrafts: ComposerDrafts {
    private let texts = Mutex<[PublicKey: [DraftPlace: KeptDraft]]>([:])
    private let room = Mutex(Int.max)
    private let age = Mutex<Int64>(0)

    /// As on a device that is full after so many more. One that is removed needs no room.
    func setRoom(_ count: Int) { room.withLock { $0 = count } }

    /// As if what is saved from now on were so many seconds old.
    func setAge(_ seconds: Int64) { age.withLock { $0 = seconds } }

    func saveDraft(_ draft: ThreadDraft, at place: DraftPlace, account: PublicKey) throws {
      if !draft.isEmpty {
        try room.withLock { room in
          guard room > 0 else { throw CocoaError(.fileWriteOutOfSpace) }
          room -= 1
        }
      }
      let savedAt = Int64(Date.now.timeIntervalSince1970) - age.withLock { $0 }
      let kept = KeptDraft(place: place, draft: draft, savedAt: savedAt)
      texts.withLock { $0[account, default: [:]][place] = draft.isEmpty ? nil : kept }
    }

    func draft(at place: DraftPlace, account: PublicKey) -> ThreadDraft? {
      texts.withLock { $0[account]?[place]?.draft }
    }

    func drafts(account: PublicKey) -> [KeptDraft] {
      texts.withLock { $0[account].map { Array($0.values) } ?? [] }
        .sorted { ($0.savedAt ?? 0) > ($1.savedAt ?? 0) }
    }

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

  /// The accounts' own timelines and their places in memory, for the fixture accounts and the tests.
  final class MemoryUserTimelines: UserTimelineStore {
    private struct Account {
      var timelines: Data?
      var places: [String: MemoryHomePosition] = [:]
    }

    private let accounts = Mutex<[PublicKey: Account]>([:])

    func userTimelines(of account: PublicKey) -> Data? { accounts.withLock { $0[account]?.timelines } }

    func saveUserTimelines(_ timelines: Data, of account: PublicKey) {
      accounts.withLock { $0[account, default: Account()].timelines = timelines }
    }

    func position(in place: String, of account: PublicKey) -> any HomePositionStore {
      accounts.withLock { accounts in
        let position = accounts[account]?.places[place] ?? MemoryHomePosition()
        accounts[account, default: Account()].places[place] = position
        return position
      }
    }

    func deletePlace(_ place: String, of account: PublicKey) {
      accounts.withLock { $0[account]?.places[place] = nil }
    }

    func forgetPeople(of subject: TimelineSubject, for account: PublicKey) {}
    func keepSearches(_ kept: [TimelineSearch: Set<RelayURL>], of account: PublicKey) {}

    func places(of account: PublicKey) -> [String] { accounts.withLock { $0[account]?.places.keys.sorted() ?? [] } }

    func removeAll(of account: PublicKey) { accounts.withLock { $0[account] = nil } }
  }
#endif
