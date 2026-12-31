import HomeTimeline
import NostrKit
import Testing

@testable import TimelineSources

/// What the card of a quoted or reposted note draws (decision 0002, "Resolvers"): every state's line for a quote and a
/// repost, read from the card's state, and mobile data mode's load button. The drawn card and the row's card are the
/// app's `HomeNoteCardTests`.
@MainActor
struct HomeNoteCardTests {
  /// A synthetic key: a lowercase hex number of 64 digits.
  static func key(_ number: Int) -> PublicKey {
    guard let key = PublicKey(hex: String(repeating: "0", count: 56) + String(format: "%08x", number)) else {
      preconditionFailure("key")
    }
    return key
  }

  static let poster = key(1)
  static let author = key(2)
  static let named = key(3)
  static let noteID = HomeFixtures.event(author, 50).id

  enum Kind: String, CaseIterable { case quote, repost }

  /// A post of `kind` whose card is in `state`; a repost names `named` as its target's author and draws `body` as its
  /// target's post.
  static func post(_ kind: Kind, _ state: HomeCardNote.State, body: HomePost? = nil) -> HomePost {
    let card = HomeCardNote(name: .id(noteID), state: state)
    switch kind {
    case .quote:
      return HomePost(
        id: HomeFixtures.event(poster, 100).id, author: poster, createdAt: 100, text: "look",
        quote: .id(noteID), card: card)
    case .repost:
      return HomePost(
        id: HomeFixtures.event(poster, 100, kind: 6).id, author: poster, createdAt: 100, text: "",
        body: .repost(target: .id(noteID), targetAuthor: named, post: body), card: card)
    }
  }

  static func content(_ kind: Kind, _ state: HomeCardNote.State, mobileData: Bool = false) -> HomeNoteCardContent {
    let post = post(kind, state)
    return switch kind {
    case .quote: .quote(post, mobileData: mobileData)
    case .repost: .repost(post, targetAuthor: named, mobileData: mobileData)
    }
  }

  static func note(_ text: String = "the note", name: String? = "Carol", warning: String? = nil, kind: Int = 1)
    -> HomeRepostedNote
  {
    HomeRepostedNote(
      author: author, text: text, profile: name.map { HomeProfile(name: $0, picture: nil) }, contentWarning: warning,
      kind: kind)
  }

  @Test(arguments: Kind.allCases)
  func everyStateDrawsItsLine(kind: Kind) {
    let placeholder = kind == .quote ? "Quoted post" : "Loading post"
    let loading = Self.content(kind, .loading)
    #expect(loading.title == (kind == .quote ? nil : HomeKeyLabel.short(Self.named)))
    #expect(loading.text == nil && loading.status.text == placeholder && loading.load == nil)

    let shown = Self.content(kind, .note(Self.note()))
    #expect(shown.title == "Carol" && shown.text == "the note" && shown.load == nil)
    #expect(Self.content(kind, .note(Self.note(name: nil))).title == HomeKeyLabel.short(Self.author))

    let ends: [(HomeCardNote.State, String)] = [
      (.note(.deleted(by: Self.author)), "Deleted post"),
      (.note(Self.note(warning: "spoiler")), "Content warning: spoiler"),
      (.note(Self.note(warning: "")), "Content warning"),
      (.note(Self.note(kind: 9802)), "Unsupported post (kind 9802)"),
      (.notFound, "Post not found"),
      (.failed, "Couldn't load post"),
    ]
    for (state, line) in ends {
      let content = Self.content(kind, state)
      #expect(content.text == nil, "\(line)")
      #expect(content.status.text == line)
      #expect(content.load == nil, "no button outside mobile data mode: \(line)")
    }
  }

  /// R7: in mobile data mode a card left not found or failed shows the load button for its note; no other state does.
  @Test(arguments: Kind.allCases)
  func theLoadButtonShowsOnlyForANoteLeftNotFoundOrFailedInMobileData(kind: Kind) {
    #expect(Self.content(kind, .notFound, mobileData: true).load == .id(Self.noteID))
    #expect(Self.content(kind, .failed, mobileData: true).load == .id(Self.noteID))
    for state: HomeCardNote.State in [.loading, .note(Self.note()), .note(.deleted(by: Self.author))] {
      #expect(Self.content(kind, state, mobileData: true).load == nil)
    }
  }

  /// "My relays only": a note nobody else was asked for says so. One that could not be loaded was asked for in vain, which
  /// says nothing about who has it.
  @Test func aNoteNotFoundOnTheOwnRelaysSaysWhereItWasLookedFor() {
    func line(_ state: HomeCardNote.State) -> String {
      HomeNoteCardContent.quote(Self.post(.quote, state), mobileData: false, ownRelaysOnly: true).status.text
    }
    #expect(line(.notFound) == "Not found on your relays")
    #expect(line(.failed) == "Couldn't load post")
  }

  /// A repost's card draws its card's state, never its body's note (which only a kind 1 target carries).
  @Test func aRepostsCardDrawsTheCardNeverTheBody() {
    let bodyNote = HomePost(id: Self.noteID, author: Self.author, createdAt: 50, text: "the body's copy")
    let notFound = HomeNoteCardContent.repost(
      Self.post(.repost, .notFound, body: bodyNote), targetAuthor: Self.named, mobileData: false)
    #expect(notFound.text == nil && notFound.status.text == "Post not found")
    let unsupported = HomeNoteCardContent.repost(
      Self.post(.repost, .note(Self.note(kind: 9802))), targetAuthor: Self.named, mobileData: false)
    #expect(unsupported.status.text == "Unsupported post (kind 9802)")
    let shown = HomeNoteCardContent.repost(
      Self.post(.repost, .note(Self.note("the card's note"))), targetAuthor: Self.named, mobileData: false)
    #expect(shown.text == "the card's note")
  }
}
