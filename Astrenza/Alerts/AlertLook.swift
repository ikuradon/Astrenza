import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// Asks some of an account's own relays for what names it, over a sync that does nothing else (decision 0017): it is
/// never launched, and it does not follow the app's lifecycle, since the app is not in front.
@MainActor
final class AlertLook {
  struct Question {
    let relays: [RelayURL]
    /// How far back a relay is asked that was not asked before, and up to when.
    let begin: Int64
    let now: Int64
    let path: NetworkPathStatus
    /// Nil: a relay that wants to know who is reading is left out.
    let signer: (any EventSigner)?
  }

  /// Asked again below where a relay was asked last: an event can reach it some minutes after its date.
  private nonisolated static let lead: Int64 = 600

  private let account: PublicKey
  private let sync: any AccountSync
  private var asking: Task<Void, Never>?
  private var isOver = false

  /// Only for an account on the list, like every sync of the app.
  init(account: PublicKey, backend: any AccountBackend) throws {
    guard backend.accounts.contains(account) else { throw AccountNotListed() }
    self.account = account
    sync = try backend.makeSync(account: account, settings: backend.settings(for: account))
  }

  /// Returns once each relay answered, after `limit` or `end()`: the sync has stopped by then. `living`: the sync of the
  /// account whose screens are open, when there is one.
  func run(
    _ question: Question, limit: Duration, telling living: @escaping @MainActor () -> (any AccountSync)?
  ) async {
    let stored = await sync.storedEventsCountingMarks()
    if !isOver {
      let asking = Task { await self.ask(question) }
      self.asking = asking
      let timer = Task {
        guard (try? await Task.sleep(for: limit)) != nil else { return }
        asking.cancel()
      }
      await asking.value
      timer.cancel()
    }
    let last = await sync.stopStored()
    var mark = stored.marksBefore
    for await events in stored.events {
      if events.isEmpty { mark += 1 } else { await living()?.tell(stored: events) }
      if mark >= last { return }
    }
  }

  /// Ends the questions: what came until now counts.
  func end() {
    isOver = true
    asking?.cancel()
  }

  /// One question to each relay, at the same time: one page of the newest. What it leaves open stays open in the relay's
  /// coverage, and the tab asks for it.
  private func ask(_ question: Question) async {
    let (sync, account, begin, now) = (self.sync, account, question.begin, question.now)
    await sync.setSigner(question.signer)
    await sync.knowOwnRelays()
    await sync.setNetworkPath(question.path)
    await withTaskGroup { group in
      for relay in question.relays {
        group.addTask {
          var spec = QuerySpec(
            authors: [], kinds: MentionsFeed.kinds, tags: ["p": [account.hex]], until: now, pages: 1)
          (spec.relays, spec.asksAgain) = ([relay], true)
          let covered = await sync.queryCoverage(spec, leavingOut: []).last?.upperBound ?? begin
          spec.since = max(0, min(covered, now) - Self.lead)
          for await case .ended in await sync.query(spec, readsLocal: false) { return }
        }
      }
    }
  }
}
