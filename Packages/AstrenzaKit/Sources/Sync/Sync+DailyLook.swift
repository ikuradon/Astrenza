import Foundation
import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

// The daily look (`DailyLook`): what its machine asks of the store, and what is kept with the account.
extension Sync {
  private static let lookName = "daily-look"
  private static let learnedRelaysName = "learned-relays"

  private struct StoredLook: Codable {
    let began: Int64?
    let asked: [String]
    let ended: Int64?
  }

  private struct StoredEntry: Codable {
    let author: String
    let relay: String
    let found: Int64
  }

  /// The machine is about to look: who was quiet since then.
  func beginLook(_ people: [PublicKey], since: Int64) {
    guard !environment.savesPower() else {
      inbox.append(.sync(.look(.notNow)))
      return
    }
    // When it cannot be read nobody counts as quiet: they are asked for one day like the others.
    let wrote = (try? store.authors(among: people, kinds: DailyLook.postKinds, since: since)) ?? Set(people)
    inbox.append(.sync(.look(.quiet(Set(people).subtracting(wrote)))))
  }

  /// A comparison goes out with what is stored of what it asks for. When that cannot be read everything is missing.
  func withKnown(_ spec: RequestSpec) -> RequestSpec {
    guard spec.operation == .compare, let filter = spec.filters.first else { return spec }
    var spec = spec
    spec.known = (try? store.known(matching: filter)) ?? []
    return spec
  }

  /// The look stopped until the next time, or is done: then it says where people write.
  func looked(_ kept: DailyLook.Kept, isDone: Bool, plan: OutboxPlan) async {
    save(StoredLook(began: kept.began, asked: kept.asked.sorted().map(\.string), ended: kept.ended), as: Self.lookName)
    guard isDone else { return }
    let finds = await writer.takeFinds()
    guard !stopped, var learned = machine?.learnedRelays else { return }
    let before = learned
    let since = unixNow - 86_400
    learned.learn(
      from: finds, plan: plan, at: unixNow,
      recent: { author in
        let posts = try? store.events(matching: Filter(authors: [author], kinds: DailyLook.postKinds, since: since))
        return (posts ?? []).map(\.id)
      }, holders: { (try? store.relays(seen: $0)) ?? [] })
    guard learned != before else { return }
    save(
      learned.entries.sorted { $0.key < $1.key }.map {
        StoredEntry(author: $0.key.hex, relay: $0.value.relay.string, found: $0.value.found)
      }, as: Self.learnedRelaysName)
    inbox.append(.sync(.learned(learned)))
  }

  /// When what is stored cannot be read the next look is due, and learns anew.
  func storedLook() -> DailyLook.Kept {
    guard let stored: StoredLook = read(Self.lookName) else { return DailyLook.Kept() }
    return DailyLook.Kept(
      began: stored.began, asked: Set(stored.asked.compactMap(RouteDiscovery.usableRelay)), ended: stored.ended)
  }

  func storedLearnedRelays() -> LearnedRelays {
    let stored: [StoredEntry] = read(Self.learnedRelaysName) ?? []
    let entries = stored.compactMap { entry -> (PublicKey, LearnedRelays.Entry)? in
      guard let author = PublicKey(hex: entry.author), let relay = RouteDiscovery.usableRelay(entry.relay),
        !BootstrapRelays.isIndex(relay)
      else { return nil }
      return (author, LearnedRelays.Entry(relay: relay, found: entry.found))
    }
    return LearnedRelays(entries: Dictionary(entries) { first, _ in first })
  }

  private func read<Value: Decodable>(_ name: String) -> Value? {
    guard let data = try? store.accountSettings(name: name, account: account) else { return nil }
    return try? JSONDecoder().decode(Value.self, from: data)
  }

  /// One that could not be saved is found out again.
  private func save(_ value: some Encodable, as name: String) {
    guard let data = try? JSONEncoder().encode(value) else { return }
    try? store.saveAccountSettings(data, name: name, account: account)
  }
}
