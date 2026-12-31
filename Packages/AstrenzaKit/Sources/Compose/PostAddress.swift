import NostrKit
import RelayCore

extension NostrURI {
  /// The longest relay address an `nevent` can hold (one byte of length).
  static let relayBytes = 255

  /// The `nostr:` address to share a post by: an `nevent` with everything known about where it is, so that another app
  /// finds it; a `note` only when nothing but the id is known. At most three relays, the first ones given.
  public static func address(
    of post: EventID, author: PublicKey? = nil, kind: Int? = nil, seenOn relays: [RelayURL] = []
  ) -> String {
    let hints = hints(relays)
    let kind = kind.flatMap { Event.kindRange.contains($0) ? $0 : nil }
    let isBare = author == nil && kind == nil && hints.isEmpty
    let entity: NIP19Entity =
      isBare ? .note(post) : .nevent(EventPointer(id: post, relays: hints, author: author, kind: kind))
    guard let address = try? uri(for: entity) else { preconditionFailure("every field was made to fit") }
    return address
  }

  /// The address of every version of an addressable event, an `naddr`: relays drop the old ones, and with them what an
  /// `nevent` leads to. Nil when its identifier is too long for one.
  public static func address(of coordinate: EventCoordinate, seenOn relays: [RelayURL] = []) -> String? {
    try? uri(for: .naddr(AddressPointer(coordinate: coordinate, relays: hints(relays))))
  }

  /// The address to name `event` by.
  public static func address(of event: Event, seenOn relays: [RelayURL] = []) -> String {
    event.address.flatMap { address(of: $0, seenOn: relays) }
      ?? address(of: event.id, author: event.pubkey, kind: event.kind, seenOn: relays)
  }

  private static func hints(_ relays: [RelayURL]) -> [String] {
    Array(relays.map(\.string).filter { $0.utf8.count <= relayBytes }.prefix(NoteHints.relayLimit))
  }
}
