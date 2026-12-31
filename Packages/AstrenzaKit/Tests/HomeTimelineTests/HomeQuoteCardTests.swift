import ContentParser
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "quote-card-alice")
private let bob = TestSigner(label: "quote-card-bob")
private let carol = TestSigner(label: "quote-card-carol")
private let dave = TestSigner(label: "quote-card-dave")
private let carolsAvatar = "https://example.com/carol.png"
private let blob = "https://example.com/blob.png"
private let picture = "https://media.example.com/quoted.jpg"
private let otherPicture = "https://media.example.com/other.jpg"
private let page = "https://example.com/page"

private func note(_ signer: TestSigner, _ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

private func quote(_ signer: TestSigner, _ second: Int64, of quoted: Event, _ content: String = "quoting") -> Event {
  note(signer, second, content, tags: [["q", quoted.id.hex]])
}

private func repost(_ signer: TestSigner, _ second: Int64, of target: Event) -> Event {
  signer.sign(createdAt: second, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]], content: "")
}

private func carolsProfile(_ second: Int64 = 10, name: String = "Carol") -> Event {
  carol.sign(
    createdAt: second, kind: 0, tags: [["emoji", "blob", blob]],
    content: #"{"display_name":"\#(name) :blob:","name":"carol","picture":"\#(carolsAvatar)","nip05":"c@example.com"}"#)
}

private func deletion(_ signer: TestSigner, _ second: Int64, of id: EventID) -> Event {
  signer.sign(createdAt: second, kind: 5, tags: [["e", id.hex]], content: "")
}

private func loadable(_: String) -> Bool { true }

private func size(_ width: Int, _ height: Int) -> PictureSize {
  guard let size = PictureSize(width: width, height: height) else { preconditionFailure("\(width) x \(height)") }
  return size
}

/// A quote card draws its stored note (decision 0002, "Quote cards"): the note as a post with its author's profile and
/// its own resolver results, which every rule that reaches a post reaches too, at a row's and at a repost's target's
/// quote. Its layout (`HomeRowLayout.quote`) is the small card in every state without a stored kind 1 its author did not
/// delete, the cover while the note's content warning is not revealed in that row, else the note with its media's
/// layout. The text, the author line and the line of the note's own quote are fixed for its id.
struct HomeQuoteCardTests {
  /// A note with a picture without `dim`, a link, an emoji and a quote of its own.
  static func richNote(quoting nested: Event) -> Event {
    note(
      carol, 100, "carol's note :blob: \(picture) \(page)", tags: [["q", nested.id.hex], ["emoji", "blob", blob]])
  }

  @Test func aStoredNoteIsDrawnAsAPostWithItsAuthorAndParts() throws {
    let nested = note(dave, 50, "dave's note")
    let quoted = Self.richNote(quoting: nested)
    let quoting = quote(alice, 200, of: quoted)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([quoting], context: [carolsProfile(), nested, quoted], cut: false)
    let shown = try #require(home.post(quoting.id)?.quotedPost)
    #expect(shown.id == quoted.id && shown.author == carol.publicKey && shown.createdAt == 100)
    #expect(shown.profile?.name == "Carol :blob:" && shown.profile?.handle == "carol")
    #expect(shown.body == .media([HomeMedia(url: picture, isVideo: false)]))
    #expect(shown.emoji == ["blob": blob])
    // Its own quote is a line: named, never a card, never waited for.
    #expect(shown.quote == nested.postName && shown.card == nil)
    #expect(!home.waitsForCard(nested))
    let layout = try #require(home.post(quoting.id)?.rowLayout(loadable: loadable))
    #expect(layout.quote == .note(media: .single(aspect: HomeMediaLayout.capAspect)))
    // The note is context, no row of its own.
    #expect(home.order.count == 1)
  }

  @Test func everyStateWithoutAStoredKind1IsTheSmallCard() {
    let missing = note(carol, 100, "missing")
    let failing = note(carol, 101, "failing")
    let deleted = note(carol, 90, "deleted")
    let highlight = carol.sign(createdAt: 80, kind: 9802, content: "a highlight")
    let loading = note(carol, 70, "loading")
    let quotes = [missing, failing, deleted, highlight, loading].enumerated().map {
      quote(alice, 200 + Int64($0.offset), of: $0.element)
    }
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start(quotes, context: [deletion(carol, 95, of: deleted.id), deleted, highlight], cut: false)
    _ = home.notesEnded(notFound: [missing.postName], failed: [failing.postName])
    for quoting in quotes {
      #expect(home.post(quoting.id)?.rowLayout(loadable: loadable).quote == .small, "\(quoting.id)")
      #expect(home.post(quoting.id)?.quotedPost == nil)
    }
    #expect(home.post(quotes[3].id)?.card?.note?.kind == 9802)
  }

  @Test func theNoteArrivingChangesTheLayoutOnce() {
    let quoted = note(carol, 100, "carol's note")
    let quoting = quote(alice, 200, of: quoted)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([quoting], cut: false)
    func layout() -> HomeQuoteLayout? { home.post(quoting.id)?.rowLayout(loadable: loadable).quote }
    #expect(layout() == .small)
    #expect(home.notesEnded(notFound: [quoted.postName], failed: []) == [quoting.id])
    #expect(layout() == .small)
    #expect(home.notesEnded(notFound: [], failed: [quoted.postName]) == [quoting.id])
    #expect(layout() == .small)
    #expect(home.ingest([quoted]).resolved == [quoting.id])
    #expect(layout() == .note(media: nil))
  }

  @Test func aDeletionAfterTheNoteShowedIsTheSmallCard() {
    let quoted = note(carol, 100, "carol's note")
    let quoting = quote(alice, 200, of: quoted)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([quoting], context: [quoted], cut: false)
    #expect(home.post(quoting.id)?.quotedPost != nil)
    // Someone else's deletion changes nothing.
    #expect(home.ingest([deletion(bob, 300, of: quoted.id)]).resolved.isEmpty)
    #expect(home.ingest([deletion(carol, 301, of: quoted.id)]).resolved == [quoting.id])
    #expect(home.post(quoting.id)?.quotedPost == nil)
    #expect(home.post(quoting.id)?.card?.note?.isDeleted == true)
    #expect(home.post(quoting.id)?.rowLayout(loadable: loadable).quote == .small)
  }

  /// The note's content warning covers it in every row until that row's reveal; the reveal is one way, and a row
  /// without a covered note changes nothing.
  @Test func aCoveredNoteIsCoveredUntilItsRowRevealsIt() {
    let covered = note(carol, 100, "covered \(picture)", tags: [["content-warning", "spoiler"]])
    let plain = note(carol, 90, "plain")
    let first = quote(alice, 200, of: covered)
    let second = quote(bob, 190, of: covered)
    let other = quote(alice, 180, of: plain)
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = home.start([first, second, other], context: [covered, plain], cut: false)
    func layout(_ id: EventID) -> HomeQuoteLayout? { home.post(id)?.rowLayout(loadable: loadable).quote }
    #expect(layout(first.id) == .covered && layout(second.id) == .covered)
    #expect(home.revealQuote(of: first.id) == [first.id])
    #expect(layout(first.id) == .note(media: .single(aspect: HomeMediaLayout.capAspect)))
    #expect(layout(second.id) == .covered)
    #expect(home.revealQuote(of: first.id).isEmpty)
    #expect(home.revealQuote(of: other.id).isEmpty)
    #expect(layout(other.id) == .note(media: nil))
    // A note not stored yet has nothing to reveal.
    var waiting = HomeMaterializer(authors: [alice.publicKey])
    _ = waiting.start([first], cut: false)
    #expect(waiting.revealQuote(of: first.id).isEmpty)
    // The reveal is kept when the note is filled again, and a deletion still shrinks the card.
    #expect(home.ingest([deletion(carol, 300, of: covered.id)]).resolved == [first.id, second.id])
    #expect(layout(first.id) == .small && home.post(first.id)?.card?.revealed == true)
  }

  /// Where warnings are always opened, everything a row draws is open as it comes: the post, what a repost draws and
  /// what a quote card draws. A post taken in before stays covered.
  @Test func aListThatOpensWarningsTakesEveryPostOpen() {
    let covered = note(carol, 100, "covered \(picture)", tags: [["content-warning", "spoiler"]])
    let before = note(alice, 150, "before", tags: [["content-warning", ""]])
    let own = note(alice, 200, "own", tags: [["content-warning", ""]])
    let quoting = quote(alice, 210, of: covered)
    let reposting = repost(alice, 220, of: covered)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([before], cut: false)
    home.opensWarnings = true
    _ = home.ingest([own, quoting, reposting], context: [covered])
    #expect(home.post(before.id)?.isCovered == true)
    #expect(home.post(own.id)?.isCovered == false && home.post(own.id)?.contentWarning == "")
    #expect(
      home.post(quoting.id)?.rowLayout(loadable: loadable).quote
        == .note(media: .single(aspect: HomeMediaLayout.capAspect)))
    #expect(home.post(reposting.id)?.repostedPost?.isCovered == false)
    // What the store brings later for a card is open too.
    let late = note(bob, 90, "late", tags: [["content-warning", "spoiler"]])
    let waiting = quote(alice, 230, of: late)
    _ = home.ingest([waiting])
    _ = home.ingest([late])
    #expect(home.post(waiting.id)?.rowLayout(loadable: loadable).quote == .note(media: nil))
  }

  /// Each resolver result reaches the note a quote card draws, at a row's quote and at a repost's target's quote, and
  /// the row reports it once; the quoted single picture's size changes the layout.
  @Test(arguments: [false, true])
  func everyResultReachesTheQuotedNote(inARepost: Bool) throws {
    let nested = note(dave, 50, "dave's note")
    let quoted = Self.richNote(quoting: nested)
    let quoting = quote(alice, 200, of: quoted)
    let row = inARepost ? repost(bob, 300, of: quoting) : quoting
    var home = HomeMaterializer(authors: [inARepost ? bob.publicKey : alice.publicKey])
    _ = home.start([row], context: [carolsProfile(), quoted, quoting], cut: false)
    func shown() throws -> HomePost {
      let post = try #require(home.post(row.id))
      return try #require(inARepost ? post.repostedPost?.quotedPost : post.quotedPost)
    }
    func layout() -> HomeRowLayout? { home.post(row.id)?.rowLayout(loadable: loadable) }
    #expect(home.apply([.image(carolsAvatar, .avatar)]) == [row.id])
    #expect(try shown().resolved.picturesReady == 1)
    #expect(home.apply([.image(blob, .emoji)]) == [row.id])
    #expect(try shown().resolved.picturesReady == 2)
    let before = layout()
    #expect(home.apply([.pictureSize(picture, size(400, 1_200))]) == [row.id])
    #expect(try shown().resolved.mediaSize == size(400, 1_200))
    #expect(layout() != before)
    // A size of a picture the note does not draw reaches nothing.
    #expect(home.apply([.pictureSize(otherPicture, size(10, 10))]).isEmpty)
    #expect(home.ingest([carolsProfile(20, name: "Carol 2")]).resolved == [row.id])
    #expect(try shown().profile?.name == "Carol 2 :blob:")
    #expect(home.revealQuote(of: row.id).isEmpty)
  }

  /// A repost of a quote: the note its target's quote card draws arriving, its reveal and its deletion change the
  /// repost's layout (`HomeRepostLayout.post`).
  @Test func aQuoteInARepostsTargetChangesTheRepostsLayout() throws {
    let quoted = note(carol, 100, "covered", tags: [["content-warning", ""]])
    let quoting = quote(alice, 200, of: quoted)
    let shared = repost(bob, 300, of: quoting)
    var home = HomeMaterializer(authors: [bob.publicKey])
    _ = home.start([shared], context: [quoting], cut: false)
    func layout() -> HomeRepostLayout? { home.post(shared.id)?.rowLayout(loadable: loadable).repost }
    #expect(layout() == .post(HomeRowLayout(quote: .small)))
    #expect(home.ingest([quoted]).resolved == [shared.id])
    #expect(layout() == .post(HomeRowLayout(quote: .covered)))
    #expect(home.revealQuote(of: shared.id) == [shared.id])
    #expect(layout() == .post(HomeRowLayout(quote: .note(media: nil))))
    #expect(home.ingest([deletion(carol, 400, of: quoted.id)]).resolved == [shared.id])
    #expect(layout() == .post(HomeRowLayout(quote: .small)))
  }

  /// A note filled after its picture's size was learned is drawn at it from its first frame.
  @Test func aNoteFilledLaterTakesTheSizeKnownForIt() throws {
    let quoted = note(carol, 100, "carol's note \(picture)")
    let quoting = quote(alice, 200, of: quoted)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([quoting], cut: false)
    _ = home.apply([.pictureSize(picture, size(300, 100))])
    _ = home.ingest([carolsProfile(), quoted])
    let shown = try #require(home.post(quoting.id)?.quotedPost)
    #expect(shown.resolved.mediaSize == size(300, 100) && shown.profile?.name == "Carol :blob:")
    #expect(home.post(quoting.id)?.rowLayout(loadable: loadable).quote == .note(media: .single(aspect: 300)))
  }

  @Test func aPostUnderItsOwnWarningAndARepostHaveNoQuoteLayout() throws {
    let quoted = note(carol, 100, "carol's note")
    let covering = note(alice, 200, "covered", tags: [["q", quoted.id.hex], ["content-warning", "x"]])
    let shared = repost(alice, 210, of: quoted)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([covering, shared], context: [quoted], cut: false)
    #expect(home.post(covering.id)?.rowLayout(loadable: loadable).quote == nil)
    #expect(home.post(shared.id)?.rowLayout(loadable: loadable).quote == nil)
    #expect(home.post(shared.id)?.quotedPost == nil)
  }

  /// A quote card's jobs: its note's lookup while it has none; then the note's author line (profile, else avatar and
  /// name emoji; no badge) and, unless covered, its text's emoji and media. No lookup of the note's own quote, nothing
  /// for a small card's deleted note.
  @Test func aQuoteAsksForItsNoteThenItsAuthorLineThenItsContent() throws {
    let nested = note(dave, 50, "dave's note")
    let quoted = Self.richNote(quoting: nested)
    let covered = note(
      carol, 90, "covered :blob: \(otherPicture)", tags: [["content-warning", ""], ["emoji", "blob", blob]])
    let deleted = note(carol, 80, "deleted")
    let quoting = quote(alice, 200, of: quoted)
    let coveredQuote = quote(alice, 190, of: covered)
    let deletedQuote = quote(alice, 180, of: deleted)
    let alicesProfile = alice.sign(createdAt: 5, kind: 0, content: #"{"name":"Alice"}"#)
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([quoting, coveredQuote, deletedQuote], context: [alicesProfile], cut: false)
    let ready: (String, ImageUse) -> Bool = { _, _ in false }
    func jobs(_ id: EventID) throws -> [ResolveJob] {
      try #require(home.post(id)).resolveJobs(ready: ready, loadable: loadable)
    }
    #expect(try jobs(quoting.id) == [.note(quoted.postName)])
    _ = home.ingest([quoted, covered, deleted, deletion(carol, 95, of: deleted.id)])
    #expect(try jobs(quoting.id) == [.profile(carol.publicKey), .image(blob, .emoji), .image(picture, .media)])
    #expect(try jobs(coveredQuote.id) == [.profile(carol.publicKey)])
    #expect(try jobs(deletedQuote.id).isEmpty)
    _ = home.ingest([carolsProfile()])
    #expect(
      try jobs(quoting.id) == [
        .image(carolsAvatar, .avatar), .image(blob, .emoji), .image(picture, .media),
      ])
    #expect(try jobs(coveredQuote.id) == [.image(carolsAvatar, .avatar), .image(blob, .emoji)])
    _ = home.revealQuote(of: coveredQuote.id)
    #expect(
      try jobs(coveredQuote.id) == [.image(carolsAvatar, .avatar), .image(blob, .emoji), .image(otherPicture, .media)])
  }

  /// The handle is the kind 0's `name` beside a `display_name`, cut like the name; none when it says what the name
  /// shown does, in capitals or not.
  @Test func theHandleIsTheNameBesideADisplayName() throws {
    let cap = ContentLimits.standard.nameBytes
    let cases: [(String, String?)] = [
      (#"{"display_name":"Carol Example","name":"carol"}"#, "carol"),
      (#"{"display_name":"Carol","name":"carol"}"#, nil),
      (#"{"name":"carol"}"#, nil),
      (#"{"display_name":"Carol","name":"Carol"}"#, nil),
      (#"{"display_name":"Carol"}"#, nil),
      (#"{"display_name":"Carol","name":""}"#, nil),
      (
        #"{"display_name":"Carol","name":"\#(String(repeating: "h", count: cap * 4))"}"#,
        String(repeating: "h", count: cap)
      ),
    ]
    for (content, handle) in cases {
      let event = carol.sign(createdAt: 1, kind: 0, content: content)
      let metadata = try #require(ProfileMetadata(event: event))
      #expect(HomeProfile(metadata).handle == handle, "\(content)")
    }
    // A handle of thousands of combining marks is cut as the name is.
    let marks = "e" + String(repeating: "\u{301}", count: cap * 2)
    #expect(
      HomeProfile(name: "Carol", picture: nil, handle: marks).handle == HomeProfile(name: marks, picture: nil).name)
  }
}
