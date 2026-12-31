import NostrKit

extension EventStore {
  /// The stored posts of these names, in no order: an article's is the newest version, the only one the store keeps.
  public func posts(named names: some Collection<PostName>) throws -> [Event] {
    let ids = names.compactMap(\.id)
    let addresses = Set(names.compactMap(\.address))
    var posts = ids.isEmpty ? [] : try events(matching: Filter(ids: ids))
    guard !addresses.isEmpty else { return posts }
    let articles = try events(
      matching: Filter(
        authors: Set(addresses.map(\.pubkey)).sorted(), kinds: [PostKinds.article],
        tagValues: ["d": addresses.map(\.identifier)]))
    // The filter mixes the authors with each other's identifiers, and any `d` tag of an event counts for it.
    posts += articles.filter { $0.articleAddress.map(addresses.contains) ?? false }
    return posts
  }

  public func post(named name: PostName) throws -> Event? { try posts(named: [name]).first }

  /// The deletions (NIP-09) that name one of these events by its id, or one of these articles by its address. Who wrote
  /// one is the reader's to check (`Event.deletes(_:)`).
  public func deletions(of ids: Set<EventID>, and articles: Set<EventCoordinate>) throws -> [Event] {
    let byID = ids.isEmpty ? [] : try events(matching: Filter(kinds: [5], tagValues: ["e": ids.map(\.hex).sorted()]))
    guard !articles.isEmpty else { return byID }
    let byAddress = try events(
      matching: Filter(
        authors: Set(articles.map(\.pubkey)).sorted(), kinds: [5], tagValues: ["a": articles.map(\.description)]))
    let known = Set(byID.map(\.id))
    return byID + byAddress.filter { !known.contains($0.id) }
  }
}
