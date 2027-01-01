/// The custom emoji a person chose, for everybody to see (NIP-51, kind 10030): single ones, and sets by anybody (kind
/// 30030). Its content is the private part, which only the account's key opens: it is carried along and never read.
public enum EmojiList {
  public static let kind = 10_030
  public static let setKind = 30_030

  /// The set a tag of the list names; nil for everything else such a list may hold.
  public static func set(of tag: Tag) -> EventCoordinate? {
    guard tag.name == "a", let address = tag.value.flatMap(EventCoordinate.init), address.kind == setKind else {
      return nil
    }
    return address
  }
}
