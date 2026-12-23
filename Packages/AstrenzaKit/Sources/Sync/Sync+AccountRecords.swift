import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

/// What `Sync.newest` found.
public enum NewestRecord: Hashable, Sendable {
  /// The newest one the relays and this device know.
  case newest(Event)
  /// Every relay that would have it answered, and there is none.
  case none
  /// Too few relays answered to know, those listed among them. One written now could wipe out what another app changed.
  case unknown(silent: [RelayURL])
}

// The account's profile, follow list and relay list are replaced as a whole, so the app changes only one it knows to be
// the newest (spec, "Writing").
extension Sync {
  /// How many of the account's write relays are asked first, and how far ahead of this device's clock an event may be
  /// dated, in seconds.
  static let recordRelays = 5
  static let recordLead: Int64 = 365 * 24 * 3600
  /// Of further relays, so many are asked at once: beside a full home plan there are no more sockets.
  static let recordsAtOnce = 4

  /// The account's newest event of the kind, for a change to it: asked now from the relays it writes to and from the
  /// index relays, which is where a changed one goes; without a known write relay, from every bootstrap relay, where
  /// discovery looks for a relay list. Never from those the reading mode or the home plan would choose: their empty
  /// answers would say nothing about it. At least half of the write relays asked first must answer; to say that there is
  /// none, every write relay and every index relay. A silent relay takes the query layer's time limit.
  public func newest(_ record: AccountRecord) async -> NewestRecord {
    let own = PublishPlanner.writeRelays(of: account, lists: storedLists(of: [account]))
    let first = own.isEmpty ? BootstrapRelays.fallback(settings.bootstrap) : Array(own.prefix(Self.recordRelays))
    guard machine != nil, !stopped, !first.isEmpty else { return .unknown(silent: []) }
    let further = own.isEmpty ? first + indexRelays : Array(own.dropFirst(Self.recordRelays))
    var groups = own.isEmpty ? [] : [first + indexRelays.filter { !first.contains($0) }]
    groups += stride(from: 0, to: further.count, by: Self.recordsAtOnce).map {
      Array(further[$0..<min($0 + Self.recordsAtOnce, further.count)])
    }
    var silent: [RelayURL] = []
    var newest: Event?
    for (number, group) in groups.enumerated() {
      // The further write relays only have a word in whether there is none.
      if number > 0, !own.isEmpty, newest != nil || !silent.isEmpty { break }
      guard let unanswered = await silentRelays(among: group, for: record),
        let stored = try? store.events(matching: Filter(authors: [account], kinds: [record.rawValue]))
      else { return .unknown(silent: []) }
      silent += unanswered
      newest = RouteDiscovery.newest(stored, kind: record.rawValue)[account]
    }
    let answered = first.count { !silent.contains($0) }
    guard answered > 0, answered * 2 >= first.count else { return .unknown(silent: silent) }
    if let newest { return .newest(newest) }
    return silent.isEmpty ? .none : .unknown(silent: silent)
  }

  /// Asks these relays for the account's event. Returns those that did not answer, or whose answer could not be stored;
  /// nil: nothing was asked.
  private func silentRelays(among relays: [RelayURL], for record: AccountRecord) async -> [RelayURL]? {
    var spec = QuerySpec(
      authors: [account], kinds: [record.rawValue], until: unixNow + Self.recordLead, recordsCoverage: false)
    spec.relays = relays
    var end: QueryEnd?
    for await case .ended(let value) in await query(spec, readsLocal: false) {
      end = value
      break
    }
    guard case .partial(let reasons) = end else { return end == nil ? nil : [] }
    var silent: Set<RelayURL> = []
    for reason in reasons {
      switch reason {
      case .stopped(let relay, _), .unstored(let relay): silent.insert(relay)
      case .mobileData: continue
      case .noRelay, .paused, .search: return nil
      }
    }
    return relays.filter(silent.contains)
  }

  /// The account changed its follow list or its relay list, or discarded one no relay took: Home and Mentions move to
  /// what counts now through a discovery in the background. One that is running read the old list, so another follows it.
  /// What waits to be sent goes to the relays of a new relay list as well.
  func recordChanged(_ record: AccountRecord) async {
    guard record != .profile else { return }
    if record == .relays { await moveOutbox() }
    backgroundDiscoveryPending = true
    await startPendingDiscovery()
  }

  /// Every event no relay took yet gets the account's write relays of now beside those it has: the ones it was written
  /// for may be gone, which is why the list was changed. One whose relays are still looked up gets them there.
  private func moveOutbox() async {
    let waiting = outbox.entries.values.filter {
      $0.status == .waiting && $0.isPlanned && $0.event.kind != RelayLists.relayListKind
    }
    for entry in waiting.sorted(by: { $0.id < $1.id }) {
      await feedOutbox(.planned(entry.id, plannedRelays(of: entry)))
    }
  }
}
