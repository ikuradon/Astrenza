import Compose
import NostrKit
import Store
import UIKit

/// The drafts of one account (docs/spec.md, W7), read and written off the main actor: the store does one thing after the
/// other, and while it does something long the app must not stand still. What is saved is found by every read from that
/// moment. It is written in the order it came, of each place only the last, also when the app is left meanwhile.
@MainActor
final class DraftKeeper {
  private struct Unwritten: Equatable {
    let place: DraftPlace
    let draft: ThreadDraft
  }

  private let account: PublicKey
  private let store: () -> (any ComposerDrafts)?
  private var waiting: [Unwritten] = []
  private var writing: Task<Void, Never>?
  private var saves = 0

  init(account: PublicKey, store: @escaping () -> (any ComposerDrafts)?) {
    (self.account, self.store) = (account, store)
  }

  /// An empty one removes the draft.
  func save(_ draft: ThreadDraft, at place: DraftPlace) {
    saves += 1
    waiting.removeAll { $0.place == place }
    waiting.append(Unwritten(place: place, draft: draft))
    guard writing == nil else { return }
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
      await Task.detached { try? store?.saveDraft(next.draft, at: next.place, account: account) }.value
      // Unless another one came for the place meanwhile.
      if waiting.first == next { waiting.removeFirst() }
    }
  }

  func draft(at place: DraftPlace) async -> ThreadDraft {
    while true {
      if let unwritten = waiting.first(where: { $0.place == place }) { return unwritten.draft }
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
    return await Task.detached { (try? store?.drafts(account: account)) ?? [] }.value
  }

  /// Returns once nothing waits to be written.
  func written() async {
    while let writing { await writing.value }
  }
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
