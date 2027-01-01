import Foundation
import HomeTimeline
import NostrKit

/// What a quote's small card or a repost's placeholder draws (decision 0002, "Resolvers", "Reposts" and "Quote cards"),
/// read from the card's state only: its author and text, or the line that shows instead of the text (a deletion, a
/// mute, a content warning, an unsupported kind, loading, not found, couldn't load), and whether mobile data mode's
/// load button shows. `HomeQuoteSmallCard` and `HomeRepostPlaceholder` draw it in their fixed frames; the button's slot is reserved
/// there in every state, whatever this says.
public struct HomeNoteCardContent: Equatable {
  public struct Status: Equatable {
    public internal(set) var text: String
    public internal(set) var symbol: String
  }

  /// The first line: the note's author (its name, else the short key), or until the note is stored the author a
  /// repost names; `nil` for a quote whose note is not stored, and for a muted note.
  public internal(set) var title: String?
  /// The note's text: of a kind that is drawn, not deleted by its author and without a content warning.
  public internal(set) var text: String?
  /// The line that shows when there is no text.
  public internal(set) var status: Status
  /// The note mobile data mode's load button asks for: a card left not found or failed (R7); `nil` when no button
  /// shows.
  public internal(set) var load: PostName?

  /// A repost's placeholder: its target's state, never the repost's body (which carries the note as a post only when
  /// it is drawn instead of the placeholder). `ownRelaysOnly`: nobody but the account's own relays
  /// was asked for the note ("My relays only"), which the card then says.
  public static func repost(
    _ post: HomePost, targetAuthor: PublicKey?, mobileData: Bool, ownRelaysOnly: Bool = false
  ) -> HomeNoteCardContent {
    HomeNoteCardContent(
      card: post.card, namedAuthor: targetAuthor, placeholder: String(localized: "Loading post"),
      mobileData: mobileData,
      ownRelaysOnly: ownRelaysOnly)
  }

  /// A quote's card.
  public static func quote(_ post: HomePost, mobileData: Bool, ownRelaysOnly: Bool = false) -> HomeNoteCardContent {
    HomeNoteCardContent(
      card: post.card, namedAuthor: nil, placeholder: String(localized: "Quoted post"), mobileData: mobileData,
      ownRelaysOnly: ownRelaysOnly)
  }

  /// The card of the account's post that somebody reacted to or reposted.
  public static func activity(_ post: HomePost, mobileData: Bool, ownRelaysOnly: Bool = false) -> HomeNoteCardContent {
    HomeNoteCardContent(
      card: post.card, namedAuthor: nil, placeholder: String(localized: "Your post"), mobileData: mobileData,
      ownRelaysOnly: ownRelaysOnly)
  }

  init(card: HomeCardNote?, namedAuthor: PublicKey?, placeholder: String, mobileData: Bool, ownRelaysOnly: Bool) {
    let note = card?.note
    let named = card?.state == .muted ? nil : namedAuthor
    title = note.map { $0.profile?.name ?? HomeKeyLabel.short($0.author) } ?? named.map(HomeKeyLabel.short)
    if let note, note.isSupported, !note.isDeleted, note.contentWarning == nil {
      text = note.text
    } else {
      text = nil
    }
    let isArticle = card?.name.address != nil
    status = Self.status(
      of: card?.state, placeholder: isArticle ? String(localized: "Article") : placeholder, ownRelaysOnly: ownRelaysOnly
    )
    if mobileData, let card, card.state == .notFound || card.state == .failed {
      load = card.name
    } else {
      load = nil
    }
  }

  private static func status(of state: HomeCardNote.State?, placeholder: String, ownRelaysOnly: Bool) -> Status {
    switch state {
    case .note(let note):
      if note.isDeleted { return Status(text: String(localized: "Deleted post"), symbol: "trash") }
      if !note.isSupported {
        return Status(text: String(localized: "Unsupported post (kind \(String(note.kind)))"), symbol: "doc")
      }
      let warning = note.contentWarning ?? ""
      return Status(
        text: warning.isEmpty ? String(localized: "Content warning") : String(localized: "Content warning: \(warning)"),
        symbol: "eye.slash")
    case .notFound:
      return Status(
        text: ownRelaysOnly ? String(localized: "Not found on your relays") : String(localized: "Post not found"),
        symbol: "questionmark.circle")
    case .failed: return Status(text: String(localized: "Couldn't load post"), symbol: "exclamationmark.triangle")
    case .muted: return Status(text: String(localized: "Muted"), symbol: "speaker.slash")
    case .loading, nil: return Status(text: placeholder, symbol: "quote.opening")
    }
  }
}
