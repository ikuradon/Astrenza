import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

/// A profile's header (decision 0002, "Profiles"): the newest kind 0 and kind 3 of its author, the badge and pictures
/// the resolvers bring; and a profile's "Posts" list leaves replies out.
struct ProfileHeaderTests {
  let alice = TestSigner(label: "profile-header-alice")
  let bob = TestSigner(label: "profile-header-bob")

  private func profile(_ time: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
    alice.sign(createdAt: time, kind: 0, tags: tags, content: content)
  }

  private func contacts(_ time: Int64, follows: [TestSigner]) -> Event {
    alice.sign(createdAt: time, kind: 3, tags: follows.map { ["p", $0.publicKey.hex] }, content: "")
  }

  @Test func theNewestProfileAndContactListAreShown() throws {
    var header = ProfileHeader(author: alice.publicKey)
    let changed1 = header.ingest([profile(200, #"{"name":"alice","about":"newer bio"}"#)])
    #expect(changed1)
    let changed2 = header.ingest([profile(100, #"{"name":"old","about":"older bio"}"#)])
    #expect(!changed2, "an older kind 0 changes nothing")
    #expect(header.profile?.name == "alice" && header.about == "newer bio")
    let changed3 = header.ingest([contacts(50, follows: [bob, bob, alice])])
    #expect(changed3)
    #expect(header.followCount == 2, "each follow once")
    let changed4 = header.ingest([contacts(40, follows: [])])
    #expect(!changed4)
    let changed5 = header.ingest([bob.sign(createdAt: 900, kind: 0, content: #"{"name":"bob"}"#)])
    #expect(!changed5, "another author")
    let changed6 = header.ingest([profile(300, "not a profile")])
    #expect(!changed6, "a kind 0 that is no profile shows nothing")
    #expect(header.profile?.name == "alice")
  }

  /// A bio is untrusted and unbounded: the header keeps its first `characterCap` Unicode scalars, so a single
  /// character of thousands of combining marks is cut too.
  @Test func theBioIsCutAtItsCap() {
    let cap = ProfileBio.characterCap
    for (length, kept) in [(cap - 1, cap - 1), (cap, cap), (cap + 1, cap), (cap * 25, cap)] {
      var header = ProfileHeader(author: alice.publicKey)
      _ = header.ingest([profile(100, #"{"about":"\#(String(repeating: "a", count: length))"}"#)])
      #expect(header.about.unicodeScalars.count == kept, "a bio of \(length)")
    }
    var marks = ProfileHeader(author: alice.publicKey)
    _ = marks.ingest([profile(100, #"{"about":"e\#(String(repeating: "\u{301}", count: cap * 2))"}"#)])
    #expect(marks.about.unicodeScalars.count == cap)
    #expect(marks.about.count == 1)
    // Never inside an address: the rest of one would lead somewhere else.
    var words = ProfileHeader(author: alice.publicKey)
    let text = String(repeating: "a", count: cap - 20) + " https://example.com/a/long/path"
    _ = words.ingest([profile(100, #"{"about":"\#(text)"}"#)])
    #expect(words.bio.runs == [.text(String(repeating: "a", count: cap - 20) + " ")])
  }

  /// Its links, hashtags and `nostr:` addresses are those of a post; the people it names are looked up by name only.
  @Test func theBioNamesPeopleAndPostsAsAPostDoes() throws {
    let note = bob.sign(createdAt: 10, kind: 1, content: "hello")
    let article = try #require(PostName(EventCoordinate(kind: 30_023, pubkey: bob.publicKey, identifier: "boats")))
    let (relay, person) = ("wss://relay.example.com", try NostrURI.uri(for: .npub(bob.publicKey)))
    let post = try NostrURI.uri(for: .nevent(EventPointer(id: note.id, relays: [relay], author: bob.publicKey)))
    let page = try NostrURI.uri(
      for: .naddr(AddressPointer(coordinate: try #require(article.address), relays: [relay])))
    var header = ProfileHeader(author: alice.publicKey)
    _ = header.ingest([profile(100, #"{"about":"\#(person) \#(post) \#(page) #boats https://www.example.com/x"}"#)])
    let hints = NoteHints(explicit: [relay], author: bob.publicKey)
    #expect(
      header.bio.runs == [
        .mention(bob.publicKey), .text(" "), .note(.id(note.id), hints: hints), .text(" "),
        .note(article, hints: hints), .text(" "), .hashtag("#boats"), .text(" "),
        .link(label: "example.com/x", url: "https://www.example.com/x"),
      ])
    let jobs = header.resolveJobs(ready: { _, _ in false }, loadable: { _ in true })
    #expect(jobs == [.profile(bob.publicKey)])
    let picture = bob.sign(createdAt: 20, kind: 0, content: #"{"name":"bob","picture":"https://example.com/b.png"}"#)
    let changed = header.ingest([picture])
    #expect(changed && header.bio.names == [bob.publicKey: "bob"])
    #expect(header.resolveJobs(ready: { _, _ in false }, loadable: { _ in true }).isEmpty)
  }

  @Test(arguments: [
    (#""https://example.com/me""#, "https://example.com/me"), (#""http://example.com""#, "http://example.com"),
    (#"" www.example.com ""#, "https://www.example.com"), (#""javascript:alert(1)""#, nil),
    (#""tel://example.com""#, nil), (#""mailto:me@example.com""#, nil), (#""my page""#, nil), (#""""#, nil), ("7", nil),
  ])
  func onlyAWebAddressIsAWebsite(written: String, opens: String?) {
    var header = ProfileHeader(author: alice.publicKey)
    _ = header.ingest([profile(100, #"{"name":"a","website":\#(written)}"#)])
    guard case .link(_, let url)? = header.website else {
      #expect(opens == nil)
      return
    }
    #expect(url == opens)
  }

  @Test func theLightningAddressIsShownWhereThereIsOne() {
    var header = ProfileHeader(author: alice.publicKey)
    _ = header.ingest([profile(100, #"{"lud16":"Alice@Pay.example.com"}"#)])
    #expect(header.lightning == "alice@pay.example.com")
    _ = header.ingest([profile(200, #"{"lud16":"nowhere"}"#)])
    #expect(header.lightning == nil)
  }

  @Test func whetherTheyFollowTheReaderIsSaidByTheirStoredListAlone() {
    var header = ProfileHeader(author: alice.publicKey, reader: bob.publicKey)
    _ = header.ingest([contacts(100, follows: [alice])])
    #expect(!header.followsReader)
    _ = header.ingest([contacts(200, follows: [alice, bob])])
    #expect(header.followsReader)
    var own = ProfileHeader(author: alice.publicKey, reader: alice.publicKey)
    _ = own.ingest([contacts(100, follows: [alice])])
    #expect(!own.followsReader)
  }

  @Test func theBadgeFollowsTheCurrentAddress() throws {
    let address = try #require(NIP05Address("alice@names.example.com"))
    let other = try #require(NIP05Address("alice@other.example.com"))
    var header = ProfileHeader(author: alice.publicKey)
    _ = header.ingest([profile(100, #"{"nip05":"alice@names.example.com"}"#)])
    let none: (String, ImageUse) -> Bool = { _, _ in false }
    #expect(header.resolveJobs(ready: none, loadable: { _ in true }) == [.nip05(alice.publicKey, address: address)])
    let changed7 = header.apply([.nip05(alice.publicKey, address, .verified)])
    #expect(changed7)
    #expect(header.nip05 == .verified)
    let changed8 = header.apply([.nip05(alice.publicKey, other, .notVerified)])
    #expect(!changed8, "a verdict for another address")
    let changed9 = header.ingest([profile(200, #"{"nip05":"alice@other.example.com"}"#)])
    #expect(changed9)
    #expect(header.nip05 == .notVerified, "the verdict kept for the new address")
    let changed10 = header.ingest([profile(300, #"{"nip05":"alice@names.example.com","name":"a"}"#)])
    #expect(changed10)
    #expect(header.nip05 == nil, "the last verdict was for another address")
  }

  @Test func theHeaderAsksForItsProfileThenItsPictures() throws {
    var header = ProfileHeader(author: alice.publicKey)
    let none: (String, ImageUse) -> Bool = { _, _ in false }
    #expect(header.resolveJobs(ready: none, loadable: { _ in true }) == [.profile(alice.publicKey)])
    _ = header.ingest([
      profile(
        100,
        #"{"name":"a :wave:","picture":"https://img.example.com/a.png","banner":"https://img.example.com/b.png","about":"hi :wave: :sun:"}"#,
        tags: [
          ["emoji", "wave", "https://img.example.com/wave.png"], ["emoji", "sun", "https://img.example.com/sun.png"],
        ])
    ])
    let jobs = header.resolveJobs(ready: none, loadable: { _ in true })
    #expect(
      jobs == [
        .image("https://img.example.com/b.png", ProfileHeader.bannerUse),
        .image("https://img.example.com/a.png", .avatar),
        .image("https://img.example.com/wave.png", .emoji), .image("https://img.example.com/sun.png", .emoji),
      ])
    #expect(header.waitingForTap(ready: none, loadable: { _ in true }) == jobs)
    let ready: (String, ImageUse) -> Bool = { url, _ in url.hasSuffix("b.png") }
    #expect(!header.waitingForTap(ready: ready, loadable: { _ in true }).contains(jobs[0]))
    #expect(header.resolveJobs(ready: none, loadable: { !$0.hasSuffix("a.png") }).count == 3)
    let changed11 = header.apply([.image("https://img.example.com/b.png", .media)])
    #expect(changed11)
    #expect(header.picturesReady == 1)
    let changed12 = header.apply([.image("https://img.example.com/elsewhere.png", .media)])
    #expect(!changed12)
  }

  /// The name and the bio follow the shared parse (decision 0002, "Content parser"): the name is cut at 256 bytes, a
  /// name with nothing left after the cut shows the short key, and a shortcode inside a URL is text.
  @Test func theNameIsCutAndTheBiosEmojiFollowTheParse() {
    var header = ProfileHeader(author: alice.publicKey)
    _ = header.ingest([
      profile(
        100, #"{"name":"\#(String(repeating: "n", count: 300))","about":"see https://example.com/:wave:/x :sun:"}"#,
        tags: [
          ["emoji", "wave", "https://img.example.com/wave.png"], ["emoji", "sun", "https://img.example.com/sun.png"],
        ])
    ])
    #expect(header.profile?.name == String(repeating: "n", count: 256))
    #expect(header.bio.emoji == ["sun": "https://img.example.com/sun.png"])
    let longFirstCharacter = "a" + String(repeating: "\u{301}", count: 200)
    _ = header.ingest([profile(200, #"{"name":"\#(longFirstCharacter)"}"#)])
    #expect(header.profile != nil)
    #expect(header.profile?.name == nil)
  }

  @Test func theExpandedBioIsTheUsersAndSurvivesANewProfile() {
    var header = ProfileHeader(author: alice.publicKey)
    header.expanded = true
    _ = header.ingest([profile(100, #"{"about":"bio"}"#)])
    #expect(header.expanded)
  }

  @Test func thePostsListLeavesRepliesOut() {
    let root = alice.sign(createdAt: 100, kind: 1, content: "root")
    let reply = alice.sign(createdAt: 200, kind: 1, tags: [["e", root.id.hex, "", "reply"]], content: "reply")
    let positional = alice.sign(createdAt: 210, kind: 1, tags: [["e", root.id.hex]], content: "old style reply")
    let repost = alice.sign(createdAt: 300, kind: 6, tags: [["e", root.id.hex]], content: "")
    var posts = HomeMaterializer(authors: [alice.publicKey], includesReplies: false)
    var all = HomeMaterializer(authors: [alice.publicKey])
    let events = [root, reply, positional, repost]
    let postRows = posts.start(events, cut: false)
    #expect(postRows == [.post(repost.id), .post(root.id)])
    let allRows = all.start(events, cut: false)
    #expect(allRows.count == 4)
  }

  /// "Media" and "Reposts" are lists of the author's own posts as well: of a picture somebody else posted there is a
  /// repost, and no post with a picture.
  @Test func theMediaAndTheRepostsListsShowThatOnly() {
    let theirs = bob.sign(createdAt: 50, kind: 1, content: "https://pictures.example.com/theirs.jpg")
    let words = alice.sign(createdAt: 100, kind: 1, content: "words, and https://example.com/page")
    let picture = alice.sign(createdAt: 200, kind: 1, content: "https://pictures.example.com/one.jpg")
    let answer = alice.sign(
      createdAt: 210, kind: 1, tags: [["e", words.id.hex, "", "reply"]],
      content: "https://pictures.example.com/two.mp4")
    let repost = alice.sign(createdAt: 300, kind: 6, tags: [["e", theirs.id.hex]], content: "")
    let events = [words, picture, answer, repost]
    func rows(_ sort: HomeCondition.Sort) -> [HomeRow] {
      var list = HomeMaterializer(authors: [alice.publicKey])
      list.only = HomeCondition(sort)
      return list.start(events, context: [theirs], cut: false)
    }
    #expect(rows(.media) == [.post(answer.id), .post(picture.id)])
    #expect(rows(.reposts) == [.post(repost.id)])
    // What comes later is judged as well.
    var list = HomeMaterializer(authors: [alice.publicKey])
    list.only = HomeCondition(.media)
    #expect(list.start([words], cut: false).isEmpty)
    let update = list.ingest([picture, repost])
    #expect(update.top + update.late + update.appended == [picture.id])
  }
}
