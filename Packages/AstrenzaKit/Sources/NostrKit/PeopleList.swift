/// A list of people somebody published (NIP-51): a follow set (kind 30000) or a starter pack (kind 39089).
public struct PeopleList: Hashable, Sendable, Identifiable {
  public static let followSetKind = 30_000
  public static let starterPackKind = 39_089
  public static let kinds = [followSetKind, starterPackKind]
  /// The name old apps kept muted people under, as a list of kind 30000: nobody wants to read those.
  private static let muted = "mute"

  public let address: EventCoordinate
  /// What its owner calls it; nil: nothing.
  public let title: String?
  /// Those everybody can read, in the list's order, each once.
  public let people: [PublicKey]
  /// It has a part only its owner can open, which may name more people.
  public let hasPrivatePart: Bool
  /// The event it was read from.
  public let event: Event

  public var id: EventCoordinate { address }

  /// `nil` for any other event.
  public init?(event: Event) {
    let address = EventCoordinate(
      kind: event.kind, pubkey: event.pubkey, identifier: event.tags.first { $0.name == "d" }?.value ?? "")
    guard Self.isList(address) else { return nil }
    self.address = address
    self.event = event
    let names = ["title", "name"].compactMap { name in event.tags.first { $0.name == name }?.value }
    title = names.first { !$0.allSatisfy(\.isWhitespace) }
    var seen: Set<PublicKey> = []
    people = event.tags.compactMap { tag in
      tag.name == "p" ? tag.value.flatMap(PublicKey.init(hex:)) : nil
    }
    .filter { seen.insert($0).inserted }
    hasPrivatePart = !event.content.allSatisfy(\.isWhitespace)
  }

  /// The address names a list of people a timeline can show.
  public static func isList(_ address: EventCoordinate) -> Bool {
    kinds.contains(address.kind)
      && address
        != EventCoordinate(
          kind: followSetKind, pubkey: address.pubkey, identifier: muted)
  }
}
