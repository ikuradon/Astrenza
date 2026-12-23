import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

// Direct messages on their way (spec, "Direct messages"; NIP-17): where people take them, and their wraps in the outbox.
// The app wraps them: nothing of what is in them is known here.
extension Sync: MessageCarrier {
  /// How many of a person's write relays are asked where they take messages.
  static let messageListRelays = 4

  /// Where these people take messages: the relays of their newest kind 10050, asked for now. Empty: they name none. A
  /// person who is missing may name some, but nobody who would know answered.
  ///
  /// Each is asked for on their own: a relay learns that somebody looks for a person, not who is in a group.
  public func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] {
    var found: [PublicKey: [RelayURL]] = [:]
    for person in people { found[person] = await messageRelays(of: person) }
    return found
  }

  /// Asks the index relays and those the person writes to, which are looked up as well when this device does not know
  /// them. That there is no list counts once half of their own relays said so, or, for somebody without any, every
  /// index relay.
  private func messageRelays(of person: PublicKey) async -> [RelayURL]? {
    var spec = QuerySpec(
      authors: [person], kinds: [RelayLists.relayListKind, RelayLists.messageRelayKind],
      until: unixNow + Self.recordLead, recordsCoverage: false)
    spec.pages = 1
    var (asked, silent): ([RelayURL], [RelayURL]) = ([], [])
    for round in 0..<2 {
      let own = PublishPlanner.writeRelays(of: person, lists: storedLists(of: [person])).prefix(Self.messageListRelays)
      let next = (Array(own) + (round == 0 ? indexRelays : [])).filter { !asked.contains($0) }
      guard machine != nil, !stopped, !next.isEmpty else { continue }
      asked += next
      silent += await silentRelays(among: next, for: spec) ?? next
    }
    let lists = Filter(authors: [person], kinds: [RelayLists.messageRelayKind])
    guard let stored = try? store.events(matching: lists) else { return nil }
    if !stored.isEmpty { return MessageRoutes.relays(of: person, lists: stored) }
    let own = PublishPlanner.writeRelays(of: person, lists: storedLists(of: [person])).filter(asked.contains)
    let deciding = own.isEmpty ? indexRelays : own
    let isAnswered = own.isEmpty ? !deciding.contains(where: silent.contains) : Self.isAnswered(by: own, silent: silent)
    return !asked.isEmpty && !deciding.isEmpty && isAnswered ? [] : nil
  }

  /// Takes wraps (kind 1059) the account made: stored and sent as `publish` does it, but each only to the relays its
  /// receiver takes messages on, or for the account's own copy without a list to those it reads from. One that was
  /// taken before is passed by, so a call that failed can be made again.
  public func publish(wraps: [Event]) async throws {
    let verified = wraps.compactMap { $0.kind == MessageRoutes.wrapKind ? VerifiedEvent(verifying: $0) : nil }
    guard verified.count == wraps.count else { throw PublishError.notVerified }
    try await outboxCall { .wraps(verified, call: $0) }
  }

  /// Stores the wraps with their entries, answers the call and sends them.
  func publish(_ wraps: [VerifiedEvent], call: Int) async {
    outboxWork.running = call
    defer { outboxWork.running = nil }
    await restoreOutbox()
    var inputs: [OutboxMachine.Input] = []
    do throws(PublishError) {
      for wrap in wraps where outbox.entries[wrap.id] == nil {
        let relays = messageRelays(for: wrap.event)
        guard !relays.isEmpty else { throw .noMessageRelays }
        guard !stopped else { throw .stopped }
        let entry = OutboxEntry(
          event: wrap.event, createdAt: unixNow, relays: relays.map { OutboxRelay(relay: $0) }, isPlanned: true,
          account: account)
        do { try await writer.store(wrap, outbox: entry, dropping: []) } catch { throw .storeFailed("\(error)") }
        inputs.append(.added(entry))
      }
      answer(call)
    } catch {
      answer(call, .failure(error))
    }
    for input in inputs { await feedOutbox(input) }
  }

  /// Where a wrap goes, as far as this device knows.
  private func messageRelays(for wrap: Event) -> [RelayURL] {
    guard let receiver = MessageRoutes.receiver(of: wrap) else { return [] }
    let lists = Filter(authors: [receiver], kinds: [RelayLists.messageRelayKind])
    let named = MessageRoutes.relays(of: receiver, lists: (try? store.events(matching: lists)) ?? [])
    guard named.isEmpty, receiver == account else { return named }
    return MessageRoutes.readRelays(of: account, lists: storedLists(of: [account]))
  }

  /// A person who names no relay any more keeps those their wrap had.
  func plannedMessageRelays(of entry: OutboxEntry) -> [RelayURL] {
    let relays = messageRelays(for: entry.event)
    return relays.isEmpty ? entry.relays.map(\.relay) : relays
  }
}
