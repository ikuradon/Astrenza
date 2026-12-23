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
  /// How many people are looked up at a time: a group has up to 50.
  private static let lookUpsAtOnce = 5

  /// Where these people take messages: the relays of their newest kind 10050, asked for now. Empty: they name none. A
  /// person who is missing may name some, but nobody who would know answered.
  ///
  /// Each is asked for on their own: a relay learns that somebody looks for a person, not who is in a group.
  public func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] {
    await withTaskGroup(of: (PublicKey, [RelayURL]?).self) { group in
      var waiting = people[...]
      func lookUpNext() {
        guard let person = waiting.popFirst() else { return }
        group.addTask { (person, await self.messageRelays(of: person)) }
      }
      for _ in 0..<Self.lookUpsAtOnce { lookUpNext() }
      var found: [PublicKey: [RelayURL]] = [:]
      for await (person, relays) in group {
        found[person] = relays
        lookUpNext()
      }
      return found
    }
  }

  /// Asks the index relays and those the person writes to, which are looked up as well when this device does not know
  /// them. That there is no list counts once half of their own relays said so, or, for somebody without any, every
  /// index relay.
  ///
  /// "My relays only" asks the account's read relays and nobody else. When they have no list there is nowhere to send a
  /// message, whatever others may know.
  private func messageRelays(of person: PublicKey) async -> [RelayURL]? {
    var spec = QuerySpec(
      authors: [person], kinds: [RelayLists.relayListKind, RelayLists.messageRelayKind],
      until: unixNow + Self.recordLead, recordsCoverage: false)
    spec.pages = 1
    let onlyOwn = readRule.mode == .ownRelays
    var (asked, silent): ([RelayURL], [RelayURL]) = ([], [])
    for round in 0..<2 {
      let own = onlyOwn ? [] : PublishPlanner.writeRelays(of: person, lists: storedLists(of: [person]))
      let next = (own.prefix(Self.messageListRelays) + (round == 0 ? listRelays : [])).filter { !asked.contains($0) }
      guard machine != nil, !stopped, !next.isEmpty else { continue }
      asked += next
      silent += await silentRelays(among: next, for: spec) ?? next
    }
    let lists = Filter(authors: [person], kinds: [RelayLists.messageRelayKind])
    guard let stored = try? store.events(matching: lists) else { return nil }
    if !stored.isEmpty { return MessageRoutes.relays(of: person, lists: stored) }
    let own =
      onlyOwn ? asked : PublishPlanner.writeRelays(of: person, lists: storedLists(of: [person])).filter(asked.contains)
    let deciding = own.isEmpty ? indexRelays : own
    let isAnswered = own.isEmpty ? !deciding.contains(where: silent.contains) : Self.isAnswered(by: own, silent: silent)
    return !asked.isEmpty && !deciding.isEmpty && isAnswered ? [] : nil
  }

  /// Takes a wrap (kind 1059) the account made: stored and sent as `publish` does it, but only to the relays its
  /// receiver takes messages on, or for the account's own copy without a list to those it reads from. One that was
  /// taken before is passed by, so a call that failed can be made again.
  public func publish(wrap: Event) async throws {
    guard wrap.kind == MessageRoutes.wrapKind, let verified = VerifiedEvent(verifying: wrap) else {
      throw PublishError.notVerified
    }
    do { try await outboxCall { .wrap(verified, call: $0) } } catch PublishError.noMessageRelays {
      throw NoMessageRelays()
    }
  }

  /// Stores the wrap with its entry, answers the call and sends it.
  func publish(wrap: VerifiedEvent, call: Int) async {
    outboxWork.running = call
    defer { outboxWork.running = nil }
    await restoreOutbox()
    guard outbox.entries[wrap.id] == nil else { return answer(call) }
    do throws(PublishError) {
      let relays = messageRelays(for: wrap.event)
      guard !relays.isEmpty else { throw .noMessageRelays }
      guard !stopped else { throw .stopped }
      let entry = OutboxEntry(
        event: wrap.event, createdAt: unixNow, relays: relays.map { OutboxRelay(relay: $0) }, isPlanned: true,
        account: account)
      do { try await writer.store(wrap, outbox: entry, dropping: []) } catch { throw .storeFailed("\(error)") }
      answer(call)
      await feedOutbox(.added(entry))
    } catch {
      answer(call, .failure(error))
    }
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
