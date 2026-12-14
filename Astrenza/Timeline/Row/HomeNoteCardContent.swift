import HomeTimeline
import NostrKit

/// What the card of a quoted or reposted note draws (decision 0002, "Resolvers"), read from the card's state only: its
/// author and text, or the line that shows instead of the text (a deletion, a content warning, an unsupported kind,
/// loading, not found, couldn't load), and whether mobile data mode's load button shows. `HomeNoteCard` draws it in its
/// fixed frame; the button's slot is reserved there in every state, whatever this says.
struct HomeNoteCardContent: Equatable {
  struct Status: Equatable {
    var text: String
    var symbol: String
  }

  /// The first line: the note's author (its name, else the short key), or until the note is stored the author a
  /// repost names; `nil` for a quote whose note is not stored.
  var title: String?
  /// The note's text: a kind 1 its author did not delete, without a content warning.
  var text: String?
  /// The line that shows when there is no text.
  var status: Status
  /// The note mobile data mode's load button asks for: a card left not found or failed (R7); `nil` when no button
  /// shows.
  var load: EventID?

  /// The card a home row draws for its post, in the list's mobile data mode (`ResolverDisplay`): a repost's target or
  /// a quote's note; `nil` when the post has none.
  @MainActor static func card(of post: HomePost, display: ResolverDisplay) -> HomeNoteCardContent? {
    switch post.body {
    case .repost(_, let targetAuthor, _): .repost(post, targetAuthor: targetAuthor, mobileData: display.mobileData)
    case .text, .media: post.quote == nil ? nil : .quote(post, mobileData: display.mobileData)
    }
  }

  /// The tap on the card's load button: the row's list loads its note (R7, the full plan).
  @MainActor static func tapLoad(_ content: HomeNoteCardContent, actions: TimelineRowActions) {
    guard let id = content.load else { return }
    actions.perform(.load(.note(id)))
  }

  /// A repost's card: its target's state, never the repost's body (which carries the note only for a kind 1).
  static func repost(_ post: HomePost, targetAuthor: PublicKey?, mobileData: Bool) -> HomeNoteCardContent {
    HomeNoteCardContent(
      card: post.card, namedAuthor: targetAuthor, placeholder: "Reposted note", mobileData: mobileData)
  }

  /// A quote's card.
  static func quote(_ post: HomePost, mobileData: Bool) -> HomeNoteCardContent {
    HomeNoteCardContent(card: post.card, namedAuthor: nil, placeholder: "Quoted note", mobileData: mobileData)
  }

  init(card: HomeCardNote?, namedAuthor: PublicKey?, placeholder: String, mobileData: Bool) {
    let note = card?.note
    title = note.map { $0.profile?.name ?? HomeKeyLabel.short($0.author) } ?? namedAuthor.map(HomeKeyLabel.short)
    if let note, note.isSupported, !note.isDeleted, note.contentWarning == nil {
      text = note.text
    } else {
      text = nil
    }
    status = Self.status(of: card?.state, placeholder: placeholder)
    if mobileData, let card, card.state == .notFound || card.state == .failed {
      load = card.id
    } else {
      load = nil
    }
  }

  private static func status(of state: HomeCardNote.State?, placeholder: String) -> Status {
    switch state {
    case .note(let note):
      if note.isDeleted { return Status(text: "Deleted note", symbol: "trash") }
      if !note.isSupported { return Status(text: "Unsupported note (kind \(note.kind))", symbol: "doc") }
      let warning = note.contentWarning ?? ""
      return Status(text: warning.isEmpty ? "Content warning" : "Content warning: \(warning)", symbol: "eye.slash")
    case .notFound: return Status(text: "Note not found", symbol: "questionmark.circle")
    case .failed: return Status(text: "Couldn't load note", symbol: "exclamationmark.triangle")
    case .loading, nil: return Status(text: placeholder, symbol: "quote.opening")
    }
  }
}
