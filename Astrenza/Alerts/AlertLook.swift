import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import Sync
import SyncCore

/// Asks some relays for what an account is to be told of, over a sync that does nothing else (decision 0017): it is
/// never launched, and it does not follow the app's lifecycle, since the app is not in front.
@MainActor
final class AlertLook {
  struct Question {
    var asks: [Ask] = []
    let now: Int64
    let path: NetworkPathStatus
    /// Nil: a relay that wants to know who is reading is left out.
    let signer: (any EventSigner)?
  }

  /// What one relay is asked for.
  struct Ask {
    let relay: RelayURL
    var authors: [PublicKey] = []
    let kinds: [Int]
    var tags: [String: [String]] = [:]
    /// Nothing before it is news.
    let begin: Int64
    /// Asked again below where the relay was asked last: an event can reach it some minutes after its date.
    var lead: Int64 = 600
    var pages = 1
  }

  private let sync: any AccountSync
  private var asking: Task<Void, Never>?
  private var isOver = false

  /// Only for an account on the list, like every sync of the app.
  init(account: PublicKey, backend: any AccountBackend) throws {
    guard backend.accounts.contains(account) else { throw AccountNotListed() }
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

  /// All at the same time, the newest first, and each time from where the app asked a relay last: what reached that one
  /// long after its date is in the next look. That a look asked is not noted in the relay's coverage. The tab goes on
  /// from there, and what came late or had no room here it would never ask for again.
  private func ask(_ question: Question) async {
    let (sync, now) = (self.sync, question.now)
    await sync.setSigner(question.signer)
    await sync.knowOwnRelays()
    await sync.setNetworkPath(question.path)
    await withTaskGroup { group in
      for ask in question.asks {
        group.addTask {
          var spec = QuerySpec(authors: ask.authors, kinds: ask.kinds, tags: ask.tags, until: now, pages: ask.pages)
          (spec.relays, spec.asksAgain) = ([ask.relay], true)
          let covered = await sync.queryCoverage(spec, leavingOut: []).last?.upperBound ?? 0
          spec.since = max(0, max(min(covered, now), ask.begin) - ask.lead)
          spec.recordsCoverage = false
          for await case .ended in await sync.query(spec, readsLocal: false) { return }
        }
      }
    }
  }
}
