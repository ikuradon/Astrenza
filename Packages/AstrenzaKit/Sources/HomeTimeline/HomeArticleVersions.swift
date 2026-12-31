import NostrKit

/// The articles (NIP-23) a list knows. A post names one by its address, or by the id of the version of then; the list
/// shows the newest version it read, the only one the store keeps, whichever of them a post names.
struct HomeArticleVersions: Sendable {
  private var newest: [EventCoordinate: HomeOrder] = [:]
  private var addresses: [EventID: EventCoordinate] = [:]
  /// When its author last took an article back, with every version up to then (NIP-09).
  private var deleted: [EventCoordinate: Int64] = [:]

  /// The version shown for a post named by its id: the id itself when it is no article's.
  func shown(_ id: EventID) -> EventID { addresses[id].flatMap { newest[$0]?.id } ?? id }

  /// The post shown for a name; nil for an article of which no version was read.
  func shown(_ name: PostName) -> EventID? {
    switch name {
    case .id(let id): shown(id)
    case .address(let address): newest[address]?.id
    }
  }

  /// A newer version than the one known, or the first.
  func isNews(_ event: Event) -> Bool {
    guard let address = event.articleAddress else { return false }
    return newest[address].map { HomeOrder(createdAt: event.createdAt, id: event.id) < $0 } ?? true
  }

  /// `event` was read, a version of the article at `address`; whether it is the newest.
  mutating func take(_ event: Event, of address: EventCoordinate) -> Bool {
    let isNews = isNews(event)
    addresses[event.id] = address
    if isNews { newest[address] = HomeOrder(createdAt: event.createdAt, id: event.id) }
    return isNews
  }

  func isDeleted(_ event: Event) -> Bool {
    guard let address = event.articleAddress, let last = deleted[address] else { return false }
    return last >= event.createdAt
  }

  /// `author` asked to delete what is at `address`, a tag's value; the version shown that this takes back.
  mutating func delete(_ address: String, by author: PublicKey, at second: Int64) -> EventID? {
    guard let address = EventCoordinate(address), address.kind == PostKinds.article, address.pubkey == author else {
      return nil
    }
    deleted[address] = max(second, deleted[address] ?? second)
    return newest[address].flatMap { $0.createdAt <= second ? $0.id : nil }
  }
}
