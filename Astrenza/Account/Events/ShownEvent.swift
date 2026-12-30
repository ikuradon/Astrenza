import NostrKit
import RelayCore
import StoreCore

/// Whose event "Show event" shows.
enum EventRequest: Identifiable, Hashable {
  /// `row`: the event of the row the post stands in, which is another one for a repost. `card`: a post it names that its
  /// card cannot draw.
  case post(EventID, row: EventID, card: EventID? = nil)
  case person(PublicKey)

  var id: Self { self }
}

/// An event as this device has it, and where it came from.
struct ShownEvent: Identifiable, Sendable {
  let id: EventID
  let kind: Int
  let createdAt: Int64
  let json: EventJSON
  let relays: [RelayURL]

  init(_ event: Event, from relays: Set<RelayURL>) {
    id = event.id
    kind = event.kind
    createdAt = event.createdAt
    json = EventJSON(event.rawJSONString)
    self.relays = relays.sorted()
  }
}

extension EventRequest {
  /// What it shows: a repost before its post, what the card names last, a person's profile before their lists. Empty: nothing of it is stored.
  func events(in store: any EventStore) throws -> [ShownEvent] {
    let events: [Event] =
      switch self {
      case .post(let post, let row, let card):
        try ((row == post ? [post] : [row, post]) + [card].compactMap(\.self)).compactMap(store.event(id:))
      case .person(let person):
        try [0, 3, 10_002].compactMap { kind in
          try store.events(matching: Filter(authors: [person], kinds: [kind], limit: 1)).first
        }
      }
    return try events.map { ShownEvent($0, from: try store.relays(seen: $0.id)) }
  }
}
