import Foundation
import NostrKit
import RelayCore
import Sync
import SyncCore
import TimelineSources

/// Asking relays for the words (NIP-50), and which ones.
extension SearchModel {
  /// Where the words go when the reader asks relays; `nil`: no relay is known that searches.
  var relays: SearchRelays? {
    let state = session.state
    return SearchRelays(
      list: searchList, device: session.settings.searchRelay.flatMap(RouteDiscovery.usableRelay),
      readRelays: state.discovery.account?.ownReadRelays ?? [],
      searching: Set(state.relays.filter(\.value.searches).keys), mobileData: state.mobileData)
  }

  /// The words may go to a relay (`SearchTerm.askable`).
  var isAskable: Bool {
    if case .words(let words) = term { SearchTerm.askable(words) != nil } else { false }
  }

  /// Asks the relays for the words. What each finds shows below what is listed, in its order.
  func askRelays() {
    if case .running = asking { return }
    guard case .words(let words) = term, let asked = SearchTerm.askable(words), let relays, let sync, let feed else {
      return
    }
    var spec = QuerySpec(authors: [], kinds: [1], search: asked, pages: 1, recordsCoverage: false)
    spec.relays = relays.relays
    asking = .running(relays)
    question = Task { [spec] in
      let end = await find(spec, on: sync, from: feed)
      if !Task.isCancelled { asking = .ended(relays, unanswered: PostDetailModel.isUnanswered(end)) }
    }
  }

  /// `nil`: the sync stopped first.
  private func find(_ spec: QuerySpec, on sync: any AccountSync, from feed: SearchFeed) async -> QueryEnd? {
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .found(let events):
        // What this device has comes first, and a post is listed once.
        await reading?.value
        guard !Task.isCancelled, let page = try? await feed.shown(events), !Task.isCancelled else { continue }
        source.append(found: page)
      case .ended(let end): return end
      case .local, .stored: continue
      }
    }
    return nil
  }

  /// Keeps the relay entered with the account's settings, for later searches; it is asked nothing yet.
  func addRelay() async {
    guard let relay = RouteDiscovery.usableRelay(newRelay.trimmingCharacters(in: .whitespacesAndNewlines)) else {
      relayRefusal = String(
        localized: "This is not a usable relay. A relay address starts with wss:// or ws:// and names a public host.")
      return
    }
    if await keep(relay) { newRelay = "" }
  }

  func forgetRelay() async { _ = await keep(nil) }

  private func keep(_ relay: RelayURL?) async -> Bool {
    var settings = session.settings
    settings.searchRelay = relay?.string
    do {
      try await session.apply(settings)
      relayRefusal = nil
      return true
    } catch {
      relayRefusal = String(localized: "The relay could not be saved.")
      return false
    }
  }
}
