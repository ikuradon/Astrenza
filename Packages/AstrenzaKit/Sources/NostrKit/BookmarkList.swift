/// The posts a person bookmarked for everybody to see (NIP-51, kind 10003). Its content is the private part, which only
/// the account's key opens: it is carried along and never read.
public enum BookmarkList {
  public static let kind = 10_003

  /// One post in it, and where it was seen.
  public struct Entry: Hashable, Sendable {
    public let name: PostName
    public let relay: String?

    public init(name: PostName, relay: String?) {
      (self.name, self.relay) = (name, relay)
    }
  }

  /// The posts its `e` tags name and the articles its `a` tags name, each once, the newest first: apps append a new one,
  /// so the last tag is the newest. Other kinds have none.
  public static func entries(in event: Event) -> [Entry] {
    guard event.kind == kind else { return [] }
    var seen: Set<PostName> = []
    return event.tags.reversed().compactMap(entry).filter { seen.insert($0.name).inserted }
  }

  /// What the tag bookmarks; nil for everything else such a list may hold.
  public static func entry(of tag: Tag) -> Entry? {
    guard let value = tag.value else { return nil }
    let name: PostName? =
      switch tag.name {
      case "e": EventID(hex: value).map(PostName.id)
      case "a": EventCoordinate(value).flatMap(PostName.init)
      default: nil
      }
    return name.map { Entry(name: $0, relay: tag[2].flatMap { $0.isEmpty ? nil : $0 }) }
  }
}
