/// The posts a person pinned to their profile (NIP-51, kind 10001).
public enum PinList {
  public static let kind = 10_001

  /// The posts its `e` tags name, each once, the newest pin first: apps append a new pin, so the last tag is the newest.
  /// Other kinds have none.
  public static func pins(in event: Event) -> [EventReference] {
    guard event.kind == kind else { return [] }
    var seen: Set<EventID> = []
    return event.tags.reversed().compactMap(EventReference.init(eTag:)).filter { seen.insert($0.id).inserted }
  }
}
