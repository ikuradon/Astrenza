import AstrenzaCore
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
  static let recordLead = QuerySpec.ownListLead
  /// How long the account's other relays are waited for before a change: long enough to connect and answer. Their word
  /// is not needed, and one of them that never answers must not hold up every follow.
  static let otherRelaysWait = Interval.seconds(4)
  /// Of further relays, so many are asked at once: beside a full home plan there are no more sockets.
  static let recordsAtOnce = 4

  /// The account's newest event of the kind, for a change to it: asked now from the relays it writes to and from the
  /// index relays, which is where a changed one goes; without a known write relay, from every bootstrap relay, where
  /// discovery looks for a relay list. At least half of the write relays asked first must answer (a relay list has
  /// another way, `relayListElsewhere`); to say that there is none, every write relay and every index relay. A silent
  /// relay takes the query layer's time limit.
  ///
  /// All other relays the account writes to or reads from are asked beside them, on mobile data too: another app may have
  /// left the newest one there alone, and a change of an older one would replace it everywhere. What they send counts,
  /// but not that they have none, nor that they are silent.
  ///
  /// "My relays only" changes nothing here: this look belongs to writing. The change goes to the index relays with a
  /// newer date, so whatever another app told them or the write relays has to be in it.
  public func newest(_ record: AccountRecord) async -> NewestRecord {
    let own = writeRelays()
    let first = own.isEmpty ? BootstrapRelays.fallback(settings.bootstrap) : Array(own.prefix(Self.recordRelays))
    guard machine != nil, !stopped, !first.isEmpty else { return .unknown(silent: []) }
    let asked = first + indexRelays.filter { !first.contains($0) }
    let spec = recordSpec(record)
    guard let (unheard, others) = await silentOwnRelays(among: own.isEmpty ? Self.groups(asked) : [asked], for: spec)
    else { return .unknown(silent: []) }
    var silent = unheard
    var newest: Event?
    // A store that cannot be read is no word that there is none.
    do { newest = try stored(record) } catch { return .unknown(silent: []) }
    // The further write relays only have a word in whether there is none: those that did not say so yet.
    for group in Self.groups(own.dropFirst(Self.recordRelays).filter { others[$0] != true }) {
      guard newest == nil, silent.isEmpty else { break }
      guard let unanswered = await silentRelays(among: group, for: spec) else { return .unknown(silent: []) }
      silent += unanswered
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
    let bootstrap = BootstrapRelays.fallback(settings.bootstrap)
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

  /// The relays to ask for the account's own lists where no change waits for them: as the planner picks them
  /// (`QuerySpec.ownLists`), so fewer on mobile data.
  func ownListRelays() -> [RelayURL] {
    machine?.queryRelays(.ownLists([], of: account), lists: storedLists(of: [account])) ?? []
  }

  /// Asks each of `groups` in turn, for a change, and beside them all other relays the account writes to or reads from,
  /// without those that fail. Returns the relays of the groups that did not answer, and whether each of the others did;
  /// nil as `silentRelays`.
  func silentOwnRelays(
    among groups: [[RelayURL]], for spec: QuerySpec
  ) async -> (silent: [RelayURL], others: [RelayURL: Bool])? {
    let failing = machine.map { $0.unavailable.union($0.cannotServe.keys) } ?? []
    let known = QueryPlanner.everyOwnRelay(
      of: account, lists: storedLists(of: [account], legacy: false), unavailable: failing)
    let others = known.filter { relay in !groups.contains { $0.contains(relay) } }
    async let unheard = silentOthers(others, for: spec)
    var silent: [RelayURL] = []
    for group in groups {
      guard let unanswered = await silentRelays(among: group, for: spec) else { return nil }
      silent += unanswered
    }
    guard let unheard = await unheard else { return nil }
    return (silent, Dictionary(uniqueKeysWithValues: others.map { ($0, !unheard.contains($0)) }))
  }

  private func silentOthers(_ relays: [RelayURL], for spec: QuerySpec) async -> [RelayURL]? {
    guard !relays.isEmpty else { return [] }
    var spec = spec
    spec.timeLimit = Self.otherRelaysWait
    return await silentRelays(among: relays, for: spec)
  }

  /// Asks these relays. Returns those that did not answer, one that may not be asked for this among them; nil when
  /// nothing was asked, or when an answer could not be stored: the event this device would go on from is not the newest
  /// then.
  func silentRelays(among relays: [RelayURL], for spec: QuerySpec) async -> [RelayURL]? {
    var spec = spec
    spec.relays = relays
    spec = allowed(spec)
    let refused = Set(relays).subtracting(spec.relays ?? [])
    var end: QueryEnd?
    for await case .ended(let value) in await query(spec, readsLocal: false) {
      end = value
      break
    }
    guard let end, let silent = Self.silent(in: end) else { return nil }
    return relays.filter { refused.contains($0) || silent.contains($0) }
  }

  /// The relays that did not answer a question; nil when nothing was asked, or an answer was not stored.
  static func silent(in end: QueryEnd) -> Set<RelayURL>? {
    var silent: Set<RelayURL> = []
    let reasons = if case .partial(let reasons) = end { reasons } else { [QueryPartialReason]() }
    for reason in reasons {
      switch reason {
      case .stopped(let relay, _), .cut(let relay, _): silent.insert(relay)
      case .mobileData: continue
      case .noRelay, .paused, .unstored: return nil
      }
    }
    return silent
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
      $0.status == .waiting && $0.isPlanned && !$0.isBroadcast && $0.event.kind != RelayLists.relayListKind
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
        // Its time begins anew with them: what no relay took for days would be given up there before it was sent.
        let lacking = added.filter { relay in !entry.relays.contains { $0.relay == relay && $0.progress == .taken } }
        if !lacking.isEmpty { inputs.append(.broadcast(event.id, lacking)) }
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
