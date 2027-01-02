import Foundation
import NostrKit
import Store
import Synchronization

// Deleting what is old, and giving the room back.
extension StorageModel {
  // MARK: - What the user asks for

  /// Keeps posts for `days`, 0: for ever. Posts that are too old for it by then go only once the user heard how many
  /// (`question`); until then the limit stays what it was.
  func keepPosts(days: Int) async {
    guard work == nil, days != limits.postDays else { return }
    outcome = nil
    if days > 0 {
      work = .counting
      let old = OldPosts(await uses(days: days).map(\.use.old))
      work = nil
      guard old.isEmpty else {
        question = Question(days: days, count: old.posts, bytes: old.bytes)
        return
      }
    }
    setPostDays(days)
    await read()
  }

  /// "Free up space": what is over the limits goes, and the room is given back to the device.
  func freeUpSpace() async {
    guard work == nil else { return }
    outcome = nil
    if limits.postDays > 0 {
      work = .counting
      await read()
      work = nil
      let old = self.old
      guard old.isEmpty else {
        question = Question(days: limits.postDays, count: old.posts, bytes: old.bytes)
        return
      }
    }
    await cleanUp()
  }

  /// The user said yes to `asked`.
  func delete(_ asked: Question) async {
    guard work == nil else { return }
    if limits.postDays != asked.days { setPostDays(asked.days) }
    await cleanUp()
  }

  private func setPostDays(_ days: Int) {
    var new = limits
    new.postDays = days
    keep(new)
  }

  private func cleanUp() async {
    work = limits.postDays > 0 ? .deletingPosts(0) : .makingRoom
    let before = await bytes()
    var outcome = Outcome()
    outcome.isIncomplete = !(await deleteOldPosts { outcome.deleted += $0 })
    work = .makingRoom
    await backend.pictureCache.deleteUnused()
    for account in backend.accounts {
      guard let storage = try? backend.storage(of: account) else { continue }
      await storage.dropEnded(but: shownPosts(of: account))
      switch await storage.compact() {
      case .done: break
      case .needsRoom(let bytes): outcome.needsRoom = max(outcome.needsRoom ?? 0, bytes)
      case .failed: outcome.isIncomplete = true
      }
    }
    if !outcome.isIncomplete { noteCleaned() }
    await read()
    outcome.freed = max(0, before - total)
    self.outcome = outcome
    work = nil
  }

  /// What everything takes at the moment, for what a clean-up freed.
  private func bytes() async -> Int64 {
    await read()
    return total
  }

  // MARK: - By itself

  /// Once a day while the app is in front: pictures nobody looked at go, posts past the end their writers gave them, and
  /// posts older than the limit the user chose.
  /// Cancelled when the app is left: it ends between two steps, and starts anew the next time.
  func cleanUpDaily() async {
    guard (try? await Task.sleep(for: patience)) != nil, await homeHasOpened(), isIdle, limits.isDue(now: now())
    else { return }
    await backend.pictureCache.deleteUnused()
    for account in backend.accounts {
      await (try? backend.storage(of: account))?.dropEnded(but: shownPosts(of: account))
    }
    guard isIdle, !Task.isCancelled else { return }
    if limits.postDays > 0 {
      (work, makesWay) = (.deletingPosts(0), true)
      let isDone = await deleteOldPosts { _ in }
      (work, makesWay) = (nil, false)
      guard isDone else { return }
    }
    noteCleaned()
    // The page may be open, or be opened again with these numbers.
    if accounts != nil { await read() }
  }

  /// None for an account that is not shown.
  private func shownPosts(of account: PublicKey) -> Set<EventID> {
    guard let tabs = app?.tabs, tabs.session.account == account else { return [] }
    return tabs.heldPosts.union(tabs.home.source?.heldPosts ?? [])
  }

  /// The first posts of the account shown are on the screen, or there are none to wait for (`HomeFirst`): a slow phone or
  /// an account just switched to can take longer than `patience`. False: the task was cancelled first.
  private func homeHasOpened() async -> Bool {
    await app?.tabs?.session.homeFirst.wait() ?? !Task.isCancelled
  }

  /// Nothing runs, and no question is open: its answer cleans up, and would find the work begun without it.
  private var isIdle: Bool { work == nil && question == nil }

  private func noteCleaned() {
    var new = limits
    new.cleanedAt = now()
    keep(new)
  }

  // MARK: - The steps

  /// False: some are left, because the task was cancelled or an account could not be cleaned now.
  private func deleteOldPosts(_ deleted: (Int) -> Void) async -> Bool {
    guard limits.postDays > 0 else { return true }
    let days = limits.postDays
    var isDone = true
    for account in backend.accounts {
      let ended = await deletePosts(of: account, olderThan: days) { count in
        deleted(count)
        if case .deletingPosts(let sofar) = work { work = .deletingPosts(sofar + count) }
      }
      isDone = isDone && ended
    }
    return isDone
  }

  private func deletePosts(of account: PublicKey, olderThan days: Int, _ deleted: (Int) -> Void) async -> Bool {
    guard let storage = try? backend.storage(of: account) else { return false }
    let second = await storage.before(days: days, now: now())
    let drafts = await storage.draftTargets()
    var from = Int64.min
    while !Task.isCancelled {
      if makesWay { guard await homeHasOpened() else { return false } }
      let isShown = app?.tabs?.session.account == account
      guard let report = await step(account, storage, before: second, keeping: drafts, from: from) else { return false }
      deleted(report.evicted.count)
      from = report.through ?? from
      guard report.isDone else { continue }
      // The sync of the account shown sweeps by itself.
      await storage.giveBack(sweeps: !isShown)
      return true
    }
    return false
  }

  /// One step. The sync of the account shown makes it between two pages, by the reading place of that moment. For
  /// another account nothing may run beside it: it is a change like a switch, so none opens meanwhile.
  private func step(
    _ account: PublicKey, _ storage: AccountStorage, before second: Int64, keeping drafts: Set<EventID>, from: Int64
  ) async -> RetentionReport? {
    guard let app else { return nil }
    if let tabs = app.tabs, tabs.session.account == account {
      return await tabs.session.cleanUp { [weak tabs] in
        await tabs?.retentionPolicy(before: second, keeping: drafts, from: from)
      }
    }
    var report: RetentionReport?
    let wait = StepWait()
    await withTaskCancellationHandler {
      await app.change { [backend] in
        guard !wait.isOver.withLock({ $0 }), app.tabs?.session.account != account, app.closing[account] == nil,
          backend.accounts.contains(account)
        else { return }
        report = await storage.evict(
          RetentionPolicy(
            before: second, accounts: [account], keptEvents: drafts.union(backend.draftKeepers.targets(of: account)),
            from: from))
      }
    } onCancel: {
      wait.isOver.withLock { $0 = true }
    }
    return report
  }
}

/// Whether the clean-up that asked for a step was cancelled. The step runs in a task of its own behind other changes
/// (`AppModel.change`), which hears nothing of that.
private final class StepWait: Sendable {
  let isOver = Mutex(false)
}
