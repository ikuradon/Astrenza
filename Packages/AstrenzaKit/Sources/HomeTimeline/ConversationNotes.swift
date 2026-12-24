import NostrKit

/// The stored notes of a conversation, each with what it answers. The tags of a note are read once, when it is put in: a
/// conversation can have thousands of notes, and each is looked at several times.
public struct ConversationNotes: Sendable {
  /// What a note says of its place.
  public struct Place: Hashable, Sendable {
    public let root: EventReference?
    public let parent: EventReference
    /// The other notes it names by position, between the start and the note it answers: it stands below them.
    let between: [EventID]
  }

  public private(set) var events: [EventID: Event] = [:]
  /// By the note's id; none for a note that answers no other.
  public private(set) var places: [EventID: Place] = [:]

  public init(_ events: some Sequence<Event> = []) {
    for event in events { insert(event) }
  }

  public subscript(id: EventID) -> Event? { events[id] }

  public mutating func insert(_ event: Event) {
    guard events.updateValue(event, forKey: event.id) == nil, let thread = event.replyThread, let parent = thread.reply
    else { return }
    places[event.id] = Place(
      root: thread.root, parent: parent, between: thread.mentions.filter { $0.marker == nil }.map(\.id))
  }

  /// Who wrote the note that `id` answers, as far as known: from the stored note, else as the tags say.
  public func answered(by id: EventID) -> PostThread.Answered? {
    places[id].map { place in
      PostThread.Answered(
        id: place.parent.id, author: events[place.parent.id]?.pubkey ?? author(namedFor: place, by: id))
    }
  }

  /// The author the tags of `id` give the note it answers.
  func author(namedFor place: Place, by id: EventID) -> PublicKey? {
    place.parent.author ?? events[id].flatMap(Self.onlyPerson)
  }

  /// Whom a note without an author in its `e` tag answers: the person of its one `p` tag.
  static func onlyPerson(named event: Event) -> PublicKey? {
    let named = event.tags.filter { $0.name == "p" }
    return named.count == 1 ? named.first?.value.flatMap(PublicKey.init(hex:)) : nil
  }
}
