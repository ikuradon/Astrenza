import Compose
import NostrKit
import Observation
import Store
import UIKit

/// The drafts of one account (docs/spec.md, W7), read and written off the main actor: the store does one thing after the
/// other, and while it does something long the app must not stand still. What is saved is found by every read from that
/// moment. It is written in the order it came, of each place only the last, also when the app is left meanwhile. What the
/// store does not take, as on a full device, is kept here while the app runs, and whoever saved it can ask. So there is one
/// for the account, whichever of its screens and writers come and go (`DraftKeepers`).
@MainActor @Observable
final class DraftKeeper {
  private struct Unwritten: Equatable {
    let place: DraftPlace
    let draft: ThreadDraft
  }

  @ObservationIgnored private let account: PublicKey
  @ObservationIgnored private let store: () -> (any ComposerDrafts)?
  @ObservationIgnored private var waiting: [Unwritten] = []
  /// What the store did not take, of no place that waits. It is tried again with the next one that is saved.
  @ObservationIgnored private var refused: [Unwritten] = []
  @ObservationIgnored private var writing: Task<Void, Never>?
  /// Another number: one was saved or removed since.
  private(set) var saves = 0

  init(account: PublicKey, store: @escaping () -> (any ComposerDrafts)?) {
    (self.account, self.store) = (account, store)
  }

  /// An empty one removes the draft.
  func save(_ draft: ThreadDraft, at place: DraftPlace) {
    saves += 1
    waiting.removeAll { $0.place == place }
    refused.removeAll { $0.place == place }
    waiting.append(Unwritten(place: place, draft: draft))
    retry()
  }

  /// Another try for what the store did not take: there may be room by now.
  func retry() {
    waiting += refused
    refused = []
    guard !waiting.isEmpty, writing == nil else { return }
    // From now on: the app may be on its way to the background.
    let time = BackgroundTime("Drafts")
    writing = Task {
      await write()
      writing = nil
      time.end()
    }
  }

  private func write() async {
    while let next = waiting.first {
      let (store, account) = (store(), account)
      let isTaken = await Task.detached {
        (try? store?.saveDraft(next.draft, at: next.place, account: account)) != nil
      }.value
      // Unless another one came for the place meanwhile.
      guard waiting.first == next else { continue }
      waiting.removeFirst()
      if !isTaken { refused.append(next) }
    }
  }

  func draft(at place: DraftPlace) async -> ThreadDraft {
    while true {
      if let unwritten = (waiting + refused).first(where: { $0.place == place }) { return unwritten.draft }
      let (store, account, before) = (store(), account, saves)
      let read = await Task.detached { try? store?.draft(at: place, account: account) }.value
      // Else what was read may be older than what was saved meanwhile.
      if saves == before { return read ?? ThreadDraft() }
    }
  }

  /// The last written first.
  func all() async -> [KeptDraft] {
    await written()
    let (store, account) = (store(), account)
    let stored = await Task.detached { (try? store?.drafts(account: account)) ?? [] }.value
    return refused.filter { !$0.draft.isEmpty }.map { KeptDraft(place: $0.place, draft: $0.draft, savedAt: nil) }
      + stored.filter { stored in !refused.contains { $0.place == stored.place } }
  }

  /// Whether the store has the draft of the place, once nothing waits any more.
  func isWritten(at place: DraftPlace) async -> Bool {
    await written()
    return !isRefused(at: place)
  }

  /// The draft of the place, or of any, is here and nowhere else.
  func isRefused(at place: DraftPlace? = nil) -> Bool {
    refused.contains { (place == nil || $0.place == place) && !$0.draft.isEmpty }
  }

  /// What the drafts answer or quote that are only here: the store does not know that these posts are needed.
  var targets: Set<EventID> {
    Set((waiting + refused).filter { !$0.draft.isEmpty }.compactMap(\.place.post))
  }

  /// Returns once nothing waits to be written.
  func written() async {
    while let writing { await writing.value }
  }
}

/// The keepers of all accounts, for as long as the app runs: a draft its store did not take is nowhere else, and must not
/// go with the session or the composer it was written in.
@MainActor
final class DraftKeepers {
  private var keepers: [PublicKey: DraftKeeper] = [:]

  /// `store`: asked for again at each use.
  func keeper(of account: PublicKey, store: @escaping () -> (any ComposerDrafts)?) -> DraftKeeper {
    if let keeper = keepers[account] { return keeper }
    let keeper = DraftKeeper(account: account, store: store)
    keepers[account] = keeper
    return keeper
  }

  /// What the account's drafts answer or quote that are only here.
  func targets(of account: PublicKey) -> Set<EventID> { keepers[account]?.targets ?? [] }

  func retry() {
    for keeper in keepers.values { keeper.retry() }
  }

  /// The account was removed, and its drafts with it.
  func forget(_ account: PublicKey) { keepers[account] = nil }
}

/// Time to end something in after the app was left, as much as iOS gives.
@MainActor
private final class BackgroundTime {
  private var task = UIBackgroundTaskIdentifier.invalid

  init(_ name: String) {
    task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
  }

  func end() {
    guard task != .invalid else { return }
    UIApplication.shared.endBackgroundTask(task)
    task = .invalid
  }
}
