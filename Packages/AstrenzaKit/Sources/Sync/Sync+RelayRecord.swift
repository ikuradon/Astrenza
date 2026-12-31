import NostrKit
import RelayCore
import StoreCore
import SyncCore

// What the account's sync knows of relays, for the advice on its own list (docs/spec.md, "Profile and relays").
extension Sync {
  /// Read from what is here: no relay is asked.
  public func relayRecord() -> RelayRecord {
    var record = RelayRecord()
    record.readsOwnRelays = settings.mode == .ownRelays
    let gone = machine?.goneRelays ?? storedGoneRelays()
    record.silent = gone.failures.mapValues { $0.tried - $0.since }
    record.refusals = RelayRecord.refusals(of: postsSent())
    if let result = discoveryResult {
      record.writers = result.follows.compactMap { result.routes[$0] }.filter { $0.source == .relayList }.map(\.relays)
    }
    let known = Set(BootstrapRelays.fallback(BootstrapRelays.defaults)).union(state.relays.keys)
    record.offered = known.filter { relay in
      RouteDiscovery.usableRelay(relay.string) == relay && !BootstrapRelays.isIndex(relay) && takesAnybody(relay)
        && gone.failures[relay] == nil && record.refusals[relay] == nil
    }
    return record
  }

  /// As far as is known now: its own page says so, or it is one of those the app brings along and says nothing else.
  private func takesAnybody(_ relay: RelayURL) -> Bool {
    guard let known = state.relays[relay] else { return BootstrapRelays.defaults.contains(relay) }
    let isOpen = known.information == .read ? known.isOpenToAll : BootstrapRelays.defaults.contains(relay)
    return isOpen && known.cannotServe == nil && known.refusedUntil == nil && !known.sessionRefused
  }

  /// The relays of each post the account wrote, the newest first.
  private func postsSent() -> [[OutboxRelay]] {
    let waiting = outbox.entries.values.filter { !$0.isBroadcast && $0.event.kind == 1 }.map { ($0.event, $0.relays) }
    // What it sent on for others says nothing about its own.
    let own = try? store.events(matching: Filter(ids: Array(state.deliveries.keys), authors: [account], kinds: [1]))
    let done = (own ?? []).compactMap { event in state.deliveries[event.id].map { (event, $0.relays) } }
    return (waiting + done).sorted { Event.listedBefore($0.0, $1.0) }.map(\.1)
  }
}
