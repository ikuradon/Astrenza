import NostrCrypto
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
  /// answers would say nothing about it. At least half of the write relays asked first must answer (a relay list has
  /// another way, `relayListElsewhere`); to say that there is none, every write relay and every index relay. A silent
  /// relay takes the query layer's time limit. "My relays only" asks the write relays all the same, since a version
  /// they have and this device never saw would be lost, but no index or bootstrap relay.
  public func newest(_ record: AccountRecord) async -> NewestRecord {
    let own = writeRelays()
    let first = own.isEmpty ? relaysBesideOwn : Array(own.prefix(Self.recordRelays))
    let indexRelays = readable(indexRelays)
    guard machine != nil, !stopped, !first.isEmpty else { return .unknown(silent: []) }
    let further = own.isEmpty ? first + indexRelays : Array(own.dropFirst(Self.recordRelays))
    let asked = first + indexRelays.filter { !first.contains($0) }
    var silent: [RelayURL] = []
    var newest: Event?
    for (number, group) in ((own.isEmpty ? [] : [asked]) + Self.groups(further)).enumerated() {
      // The further write relays only have a word in whether there is none.
      if number > 0, !own.isEmpty, newest != nil || !silent.isEmpty { break }
      guard let unanswered = await silentRelays(among: group, for: recordSpec(record)) else {
        return .unknown(silent: [])
      }
      silent += unanswered
      // A store that cannot be read is no word that there is none.
      do { newest = try stored(record) } catch { return .unknown(silent: []) }
    }
    guard Self.isAnswered(by: first, silent: silent) else {
      guard record == .relays, !own.isEmpty else { return .unknown(silent: silent) }
      return await relayListElsewhere(asked: asked, silent: silent)
    }
    if let newest { return .newest(newest) }
    return silent.isEmpty ? .none : .unknown(silent: silent)
  }

  /// The write relays of the list this device knows are gone, which is why the user changes it: waiting for their word
  /// would lock the account out for good. The other relays a list is looked for on are asked, and the newest one found
  /// counts once every index relay answered, or half of the bootstrap and index relays. That there is none, they cannot
  /// say.
  private func relayListElsewhere(asked: [RelayURL], silent: [RelayURL]) async -> NewestRecord {
    var silent = silent
    let bootstrap = relaysBesideOwn
    let indexRelays = readable(indexRelays)
    for group in Self.groups(bootstrap.filter { !asked.contains($0) }) {
      guard let unanswered = await silentRelays(among: group, for: recordSpec(.relays)) else {
        return .unknown(silent: [])
      }
      silent += unanswered
    }
    let isIndexed = !indexRelays.isEmpty && !indexRelays.contains(where: silent.contains)
    guard isIndexed || Self.isAnswered(by: bootstrap + indexRelays, silent: silent),
      let newest = try? stored(.relays)
    else { return .unknown(silent: silent) }
    return .newest(newest)
  }

  /// Where the account's lists are looked for beside its write relays: on the bootstrap relays, and with "My relays only"
  /// on its read relays, unless it has none yet.
  private var relaysBesideOwn: [RelayURL] {
    let rule = readRule
    let isOwnOnly = rule.mode == .ownRelays && !rule.readRelays.isEmpty
    return isOwnOnly ? rule.readRelays.sorted() : BootstrapRelays.fallback(settings.bootstrap)
  }

  static func isAnswered(by relays: [RelayURL], silent: [RelayURL]) -> Bool {
    let answered = relays.count { !silent.contains($0) }
    return answered > 0 && answered * 2 >= relays.count
  }

  private static func groups(_ relays: [RelayURL]) -> [[RelayURL]] {
    stride(from: 0, to: relays.count, by: recordsAtOnce).map {
      Array(relays[$0..<min($0 + recordsAtOnce, relays.count)])
    }
  }

  /// The newest one this device holds.
  private func stored(_ record: AccountRecord) throws -> Event? {
    let stored = try store.events(matching: Filter(authors: [account], kinds: [record.rawValue]))
    return RouteDiscovery.newest(stored, kind: record.rawValue)[account]
  }

  /// The relays the account writes to, as `publish` finds them; without one it takes nothing (`noWriteRelays`).
  public func writeRelays() -> [RelayURL] {
    PublishPlanner.writeRelays(of: account, lists: storedLists(of: [account]))
  }

  private func recordSpec(_ record: AccountRecord) -> QuerySpec {
    QuerySpec(authors: [account], kinds: [record.rawValue], until: unixNow + Self.recordLead, recordsCoverage: false)
  }

  /// Asks these relays. Returns those that did not answer; nil when nothing was asked, or when an answer could not be
  /// stored: the event this device would go on from is not the newest then.
  func silentRelays(among relays: [RelayURL], for spec: QuerySpec) async -> [RelayURL]? {
    var spec = spec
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
      case .stopped(let relay, _): silent.insert(relay)
      case .mobileData: continue
      case .noRelay, .paused, .unstored: return nil
      }
    }
    return relays.filter(silent.contains)
  }

  /// The account changed its follow list or its relay list, or discarded one no relay took: Home and Mentions move to
  /// what counts now through a discovery in the background. One that is running read the old list, so another follows it.
  /// What waits to be sent goes to the relays of a new relay list as well. The relays for its messages are none of
  /// discovery's; they only authenticate as its own.
  func recordChanged(_ record: AccountRecord) async {
    if record == .messageRelays { await updateOwnRelays() }
    guard record == .follows || record == .relays else { return }
    if record == .relays { await moveOutbox() }
    backgroundDiscoveryPending = true
    await startPendingDiscovery()
  }

  /// Every event no relay took yet gets the account's write relays of now beside those it has: the ones it was written
  /// for may be gone, which is why the list was changed. One whose relays are still looked up gets them there.
  func moveOutbox() async {
    let waiting = outbox.entries.values.filter {
      $0.status == .waiting && $0.isPlanned && $0.event.kind != RelayLists.relayListKind
    }
    for entry in waiting.sorted(by: { $0.id < $1.id }) {
      await feedOutbox(.planned(entry.id, plannedRelays(of: entry)))
    }
  }

  /// The relays the stored lists name for the entry now, with those it has.
  func plannedRelays(of entry: OutboxEntry) -> [RelayURL] {
    if entry.event.kind == MessageRoutes.wrapKind { return plannedMessageRelays(of: entry) }
    return PublishPlanner.relays(
      for: entry.event, lists: storedLists(of: [account] + PublishPlanner.people(of: entry.event)),
      keeping: entry.relays.map(\.relay), indexes: indexRelays, takesHints: readRule.mode == .outbox)
  }

  /// After a new relay list was stored, the account's profile and follow list go to the write relays it added, as they
  /// were signed. Without them nobody finds a name there, and those relays' empty answers would make an old copy of
  /// another device the newest one. Their entries are stored when this returns; what it returns is for the machine.
  /// `left`: the write relays before.
  func copyRecords(after list: Event, leaving left: [RelayURL]) async -> [OutboxMachine.Input] {
    guard list.kind == RelayLists.relayListKind else { return [] }
    let added = writeRelays().prefix(PublishPlanner.relayLimit).filter { !left.contains($0) }
    var inputs: [OutboxMachine.Input] = []
    for record in [AccountRecord.profile, .follows] {
      guard let event = try? stored(record) else { continue }
      if let entry = outbox.entries[event.id] {
        let known = entry.relays.map(\.relay)
        inputs.append(.planned(event.id, known + added.filter { !known.contains($0) }))
        continue
      }
      let holders = (try? store.relays(seen: event.id)) ?? []
      let lacking = added.filter { !holders.contains($0) }
      // A relay has it already: nothing here is unsent, to be tried again or discarded by the user.
      guard !lacking.isEmpty, let holder = holders.min() ?? left.first, let verified = VerifiedEvent(verifying: event)
      else { continue }
      let relays =
        [OutboxRelay(relay: holder, progress: .taken, mayHold: true)] + lacking.map { OutboxRelay(relay: $0) }
      let entry = OutboxEntry(event: event, createdAt: unixNow, relays: relays, isPlanned: true)
      guard (try? await writer.store(verified, outbox: entry, dropping: [])) != nil else { continue }
      inputs.append(.added(entry))
    }
    return inputs
  }
}
