import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "resolved-alice")
private let bob = TestSigner(label: "resolved-bob")
private let avatar = "https://example.com/alice.png"
private let blob = "https://example.com/blob.png"
private let page = "https://example.com/page"

private func profile(_ signer: TestSigner, _ second: Int64, nip05: String, tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(
    createdAt: second, kind: 0, tags: tags,
    content:
      #"{"display_name":"Alice :blob:","picture":"\#(avatar)","banner":"https://example.com/b.png","nip05":"\#(nip05)"}"#
  )
}

private func note(_ signer: TestSigner, _ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

private let alicesAddress = NIP05Address.valid("alice@example.com")

struct HomeEmojiTextTests {
  @Test func shortcodesTheEventNamesBecomeEmojiRuns() {
    let runs = HomeEmojiText.runs(
      "hi :blob: and :blob::wave: :unknown: 10:30 :", emoji: ["blob": blob, "wave": avatar])
    #expect(
      runs == [
        .text("hi "), .emoji(shortcode: "blob", url: blob), .text(" and "), .emoji(shortcode: "blob", url: blob),
        .emoji(shortcode: "wave", url: avatar), .text(" :unknown: 10:30 :"),
      ])
  }

  @Test func withoutEmojiTheTextIsOneRun() {
    #expect(HomeEmojiText.runs(":blob:", emoji: [:]) == [.text(":blob:")])
    #expect(HomeEmojiText.runs("", emoji: ["blob": blob]).isEmpty)
  }

  @Test func aTextDrawsAtMostTheLimitOfEmojiAndKeepsTheRestAsText() {
    let text = String(repeating: ":a: ", count: 3_000)
    let runs = HomeEmojiText.runs(text, emoji: ["a": blob])
    let drawn = runs.filter { if case .emoji = $0 { true } else { false } }
    #expect(drawn.count == HomeEmojiText.maximumDrawn)
    #expect(runs.count == 2 * HomeEmojiText.maximumDrawn)
    #expect(runs.last == .text(" " + String(repeating: ":a: ", count: 3_000 - HomeEmojiText.maximumDrawn)))
  }

  @Test func aTextDrawsAtMostTheLimitOfDifferentEmoji() {
    let shortcodes = (0..<30).map { "e\($0)" }
    let emoji = Dictionary(uniqueKeysWithValues: shortcodes.map { ($0, "https://example.com/\($0).png") })
    let text = shortcodes.map { ":\($0):" }.joined() + " :e0: :e25:"
    let drawn = HomeEmojiText.runs(text, emoji: emoji).compactMap { run -> String? in
      if case .emoji(let shortcode, _) = run { shortcode } else { nil }
    }
    #expect(drawn == Array(shortcodes.prefix(HomeEmojiText.maximumDistinct)) + ["e0"])
    #expect(HomeEmojiText.used(in: text, emoji: emoji).count == HomeEmojiText.maximumDistinct)
  }

  @Test func usedListsEachEmojiOnceInOrder() {
    let used = HomeEmojiText.used(in: ":b: :a: :b:", emoji: ["a": "https://example.com/a", "b": blob])
    #expect(used.map(\.shortcode) == ["b", "a"])
  }
}

struct HomeResolvedTests {
  @Test func aProfileCarriesItsAddressEmojiAndBanner() throws {
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start(
      [note(alice, 100, "hello")],
      context: [profile(alice, 50, nip05: "Alice@Example.com", tags: [["emoji", "blob", blob]])], cut: false)
    let shown = try #require(home.profile(alice.publicKey))
    #expect(shown.name == "Alice :blob:")
    #expect(shown.nip05 == alicesAddress)
    #expect(shown.emoji == ["blob": blob])
    #expect(shown.banner == "https://example.com/b.png")
  }

  @Test func aVerdictReachesThePostsOfItsAddressAndLaterOnes() throws {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let first = note(alice, 100, "one")
    let other = note(bob, 110, "bob")
    _ = home.start([first, other], context: [profile(alice, 50, nip05: "alice@example.com")], cut: false)
    let changed = home.apply([.nip05(alice.publicKey, alicesAddress, .verified)])
    #expect(changed == [first.id])
    #expect(home.post(first.id)?.resolved.nip05 == .verified)
    let later = note(alice, 200, "two")
    _ = home.ingest([later])
    #expect(home.post(later.id)?.resolved.nip05 == .verified)
    // The same verdict again changes nothing.
    #expect(home.apply([.nip05(alice.publicKey, alicesAddress, .verified)]).isEmpty)
  }

  @Test func aNewAddressDropsTheVerdictOfTheOldOne() {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let post = note(alice, 100, "one")
    _ = home.start([post], context: [profile(alice, 50, nip05: "alice@example.com")], cut: false)
    _ = home.apply([.nip05(alice.publicKey, alicesAddress, .verified)])
    let update = home.ingest([profile(alice, 60, nip05: "alice@other.example.com")])
    #expect(update.resolved == [post.id])
    #expect(home.post(post.id)?.resolved.nip05 == nil)
    // A verdict for the old address no longer applies.
    #expect(home.apply([.nip05(alice.publicKey, alicesAddress, .verified)]).isEmpty)
  }

  /// A row has a zap button only for somebody whose profile says where a zap goes.
  @Test(arguments: [
    (#"{"name":"alice","lud16":"alice@example.com"}"#, true), (#"{"name":"alice"}"#, false),
    (#"{"name":"alice","lud16":"nowhere"}"#, false),
  ])
  func onlyAProfileWithALightningAddressTakesZaps(content: String, takesZaps: Bool) {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let post = note(alice, 100, "one")
    _ = home.start([post], cut: false)
    #expect(home.post(post.id)?.profile == nil)
    _ = home.ingest([alice.sign(createdAt: 50, kind: 0, content: content)])
    #expect(home.post(post.id)?.profile?.takesZaps == takesZaps)
  }

  @Test func aReadPageReachesEveryPostLinkingItAndLaterOnes() {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let first = note(alice, 100, "see \(page)")
    _ = home.start([first], cut: false)
    let preview = LinkPreview(title: "A page", image: blob)
    #expect(home.apply([.preview(page, preview)]) == [first.id])
    #expect(home.post(first.id)?.resolved.linkRead == true)
    #expect(home.post(first.id)?.resolved.linkPreview == preview)
    let later = note(alice, 200, "again \(page)")
    _ = home.ingest([later])
    #expect(home.post(later.id)?.resolved.linkPreview == preview)
  }

  @Test func aReadyPictureRedrawsEveryPostThatDrawsItEachTime() {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let withEmoji = note(bob, 120, "hi :blob:", tags: [["emoji", "blob", blob]])
    let alicePost = note(alice, 100, "one")
    _ = home.start(
      [alicePost, withEmoji, note(bob, 90, "plain")], context: [profile(alice, 50, nip05: "a@example.com")], cut: false)
    #expect(home.apply([.image(avatar, .avatar)]) == [alicePost.id])
    #expect(home.apply([.image(blob, .emoji)]) == [withEmoji.id])
    // Loaded again after an eviction: drawn again.
    #expect(home.apply([.image(blob, .emoji)]) == [withEmoji.id])
    #expect(home.post(withEmoji.id)?.resolved.picturesReady == 2)
  }

  @Test func theJobsOfARowFollowWhatItStillLacks() throws {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let media = "https://example.com/photo.jpg"
    let post = note(alice, 100, "look :blob: \(media) \(page)", tags: [["emoji", "blob", blob]])
    _ = home.start([post], cut: false)
    let all: (String) -> Bool = { _ in true }
    let none: (String, ImageUse) -> Bool = { _, _ in false }
    var shown = try #require(home.post(post.id))
    #expect(
      shown.resolveJobs(ready: none, loadable: all) == [
        .profile(alice.publicKey), .image(blob, .emoji), .image(media, .media), .preview(page),
      ])
    _ = home.ingest([profile(alice, 50, nip05: "alice@example.com", tags: [["emoji", "blob", blob]])])
    _ = home.apply([.preview(page, LinkPreview(title: "t", image: "https://example.com/og.png"))])
    shown = try #require(home.post(post.id))
    #expect(
      shown.resolveJobs(ready: none, loadable: all) == [
        .nip05(alice.publicKey, address: alicesAddress), .image(avatar, .avatar), .image(blob, .emoji),
        .image(blob, .emoji), .image(media, .media), .image("https://example.com/og.png", .preview),
      ])
    let ready: (String, ImageUse) -> Bool = { url, _ in url != media }
    // A ready link picture whose size the card knows is not asked for again.
    let size = try #require(PictureSize(width: 1200, height: 630))
    _ = home.apply([
      .nip05(alice.publicKey, alicesAddress, .notVerified), .pictureSize("https://example.com/og.png", size),
    ])
    shown = try #require(home.post(post.id))
    #expect(shown.resolveJobs(ready: ready, loadable: all) == [.image(media, .media)])
    #expect(shown.resolveJobs(ready: none, loadable: { $0 != media }).contains(.image(media, .media)) == false)
  }

  @Test func theCellsOfAGridAskForCellPictures() throws {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let pictures = (0..<2).map { "https://example.com/\($0).jpg" }
    let post = note(alice, 100, pictures.joined(separator: " "))
    _ = home.start([post], context: [profile(alice, 50, nip05: "")], cut: false)
    let shown = try #require(home.post(post.id))
    let images = shown.resolveJobs(ready: { url, _ in url == avatar }, loadable: { _ in true }).filter {
      if case .image(_, .mediaCell) = $0 { true } else { false }
    }
    #expect(images == pictures.map { .image($0, .mediaCell) })
  }

  /// A repost whose note is not stored shows no author, so it asks for no profile: one that arrived would reach
  /// nothing, and the repost would ask for it at every window. A repost that draws its note asks for that note's
  /// author.
  @Test func aRepostCardAsksForItsNotesAuthorOnlyWhenItShowsTheNote() throws {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let target = note(bob, 100, "target")
    let shared = alice.sign(
      createdAt: 200, kind: 6, tags: [["e", target.id.hex], ["p", bob.publicKey.hex]], content: "")
    _ = home.start([shared], context: [profile(alice, 50, nip05: "")], cut: false)
    let all = { (_: String) in true }
    let none = { (_: String, _: ImageUse) in false }
    let waiting = try #require(home.post(shared.id))
    #expect(!waiting.resolveJobs(ready: none, loadable: all).contains(.profile(bob.publicKey)))
    _ = home.ingest([target])
    let shown = try #require(home.post(shared.id))
    #expect(shown.resolveJobs(ready: none, loadable: all).contains(.profile(bob.publicKey)))
  }

  /// The cover of a content warning hides the text, the media and the link card, so nothing is fetched for them; the
  /// name line still shows.
  @Test func aCoveredPostAsksOnlyForItsNameLine() throws {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let covered = note(
      alice, 100, "hi :blob: https://example.com/0.jpg \(page)",
      tags: [["emoji", "blob", blob], ["content-warning", "spoiler"]])
    _ = home.start([covered], cut: false)
    let all = { (_: String) in true }
    let none = { (_: String, _: ImageUse) in false }
    let post = try #require(home.post(covered.id))
    #expect(post.contentWarning == "spoiler")
    #expect(post.link == page)
    #expect(post.resolveJobs(ready: none, loadable: all) == [.profile(alice.publicKey)])
  }

  /// A tap could never load a video or a picture the loader refuses, so the box offers no button for them.
  @Test func theLoadButtonAsksOnlyForPicturesThatCanLoad() {
    let media = [
      HomeMedia(url: "https://example.com/0.jpg", isVideo: false),
      HomeMedia(url: "http://example.com/1.jpg", isVideo: false),
      HomeMedia(url: "https://example.com/2.mp4", isVideo: true),
      HomeMedia(url: "https://example.com/3.jpg", isVideo: false),
    ]
    let loadable = { (url: String) in url.hasPrefix("https://") }
    let waiting = HomeMedia.waitingForTap(media, ready: { url, _ in url.hasSuffix("3.jpg") }, loadable: loadable)
    #expect(waiting == [.image("https://example.com/0.jpg", .mediaCell)])
    let plain = [HomeMedia(url: "http://example.com/1.jpg", isVideo: false)]
    #expect(HomeMedia.waitingForTap(plain, ready: { _, _ in false }, loadable: loadable).isEmpty)
  }

  /// A tap on a picture that waits loads all that do; a video beside them, and a picture that is there, open at once.
  @Test func aTapLoadsThePicturesOnlyWhereOneWaits() {
    let media = ["0.jpg", "1.mp4", "2.jpg", "3.jpg"].map {
      HomeMedia(url: "https://example.com/\($0)", isVideo: $0.hasSuffix("mp4"))
    }
    let waiting = HomeMedia.waitingForTap(media, ready: { url, _ in url.hasSuffix("3.jpg") }, loadable: { _ in true })
    #expect(waiting.count == 2)
    #expect(media.map { $0.loadedByTap(waiting, .mediaCell) } == [waiting, [], waiting, []])
  }

  /// In mobile data mode a tap on the avatar asks for the avatar and the name's emoji, a tap on the text for its emoji:
  /// each only what can load and is not ready.
  @Test func theAvatarAndTheTextAskForTheirPicturesThatCanLoad() {
    let loadable = { (url: String) in url.hasPrefix("https://") }
    let other = "http://example.com/other.png"
    let named = HomeProfile(name: "Alice :blob: :other:", picture: avatar, emoji: ["blob": blob, "other": other])
    let none = { (_: String, _: ImageUse) in false }
    #expect(named.waitingForTap(ready: none, loadable: loadable) == [.image(avatar, .avatar), .image(blob, .emoji)])
    #expect(named.waitingForTap(ready: { url, _ in url == avatar }, loadable: loadable) == [.image(blob, .emoji)])
    #expect(named.waitingForTap(ready: { _, _ in true }, loadable: loadable).isEmpty)
    let text = "hi :blob: :other: :unknown:"
    let emoji = ["blob": blob, "other": other]
    #expect(HomeEmojiText.waitingForTap(text, emoji: emoji, ready: none, loadable: loadable) == [.image(blob, .emoji)])
    #expect(HomeEmojiText.waitingForTap(text, emoji: emoji, ready: { $1 == .emoji }, loadable: loadable).isEmpty)
  }

  /// The post's text has no load button: the avatar's asks for the text's emoji too, each picture once, and not for
  /// a text the row does not draw.
  @Test func theAvatarsButtonAlsoAsksForTheTextsEmoji() throws {
    let loadable = { (url: String) in url.hasPrefix("https://") }
    let none = { (_: String, _: ImageUse) in false }
    let wave = "https://example.com/wave.png"
    var home = HomeMaterializer(authors: [alice.publicKey])
    let plain = note(alice, 100, "hi :blob: :wave:", tags: [["emoji", "blob", blob], ["emoji", "wave", wave]])
    let covered = note(
      alice, 110, "hi :wave:", tags: [["emoji", "wave", wave], ["content-warning", "spoiler"]])
    _ = home.start([plain, covered], cut: false)
    let text = try #require(home.post(plain.id))
    #expect(text.waitingForAvatarTap(ready: none, loadable: loadable) == [.image(blob, .emoji), .image(wave, .emoji)])
    _ = home.ingest([profile(alice, 50, nip05: "alice@example.com", tags: [["emoji", "blob", blob]])])
    let named = try #require(home.post(plain.id))
    #expect(
      named.waitingForAvatarTap(ready: none, loadable: loadable)
        == [.image(avatar, .avatar), .image(blob, .emoji), .image(wave, .emoji)])
    #expect(named.waitingForAvatarTap(ready: { _, _ in true }, loadable: loadable).isEmpty)
    let cover = try #require(home.post(covered.id))
    #expect(
      cover.waitingForAvatarTap(ready: none, loadable: loadable) == [.image(avatar, .avatar), .image(blob, .emoji)])
  }

  @Test func aNoteAndANameWithThousandsOfDifferentEmojiAskForTheLimitEach() throws {
    let shortcodes = (0..<3_000).map { "e\($0)" }
    let tags: [NostrKit.Tag] = shortcodes.map { ["emoji", $0, "https://example.com/\($0).png"] }
    let text = shortcodes.map { ":\($0):" }.joined(separator: " ")
    let name = alice.sign(createdAt: 50, kind: 0, tags: tags, content: #"{"display_name":"\#(text)"}"#)
    var home = HomeMaterializer(authors: [alice.publicKey])
    let post = note(alice, 100, text, tags: tags)
    _ = home.start([post], context: [name], cut: false)
    let shown = try #require(home.post(post.id))
    let emoji = shown.resolveJobs(ready: { _, _ in false }, loadable: { _ in true }).filter {
      if case .image(_, .emoji) = $0 { true } else { false }
    }
    #expect(emoji.count == 2 * HomeEmojiText.maximumDistinct)
  }

  /// A post and a name keep only the emoji they draw, so matching a picture that became ready reads a few entries per
  /// row, not every tag; a picture of an emoji tagged but never drawn changes no row, and the runs stay the same.
  @Test func aPostAndANameKeepOnlyTheEmojiTheyDraw() throws {
    let shortcodes = (0..<3_000).map { "e\($0)" }
    let tags: [NostrKit.Tag] = shortcodes.map { ["emoji", $0, "https://example.com/\($0).png"] }
    let all = Dictionary(uniqueKeysWithValues: shortcodes.map { ($0, "https://example.com/\($0).png") })
    let text = "hi :e1: :e2: :e1: :nope:"
    let name = alice.sign(createdAt: 50, kind: 0, tags: tags, content: #"{"display_name":"Alice :e7:"}"#)
    var home = HomeMaterializer(authors: [alice.publicKey])
    let post = note(alice, 100, text, tags: tags)
    _ = home.start([post], context: [name], cut: false)
    let shown = try #require(home.post(post.id))
    #expect(shown.emoji == ["e1": "https://example.com/e1.png", "e2": "https://example.com/e2.png"])
    #expect(shown.profile?.emoji == ["e7": "https://example.com/e7.png"])
    #expect(HomeEmojiText.runs(text, emoji: shown.emoji) == HomeEmojiText.runs(text, emoji: all))
    #expect(home.apply([.image("https://example.com/e9.png", .emoji)]).isEmpty)
    #expect(home.apply([.image("https://example.com/e7.png", .emoji)]) == [post.id])
    #expect(home.apply([.image("https://example.com/e2.png", .emoji)]) == [post.id])
  }
}

/// The window's jobs settle: a job that succeeded is asked for again only when a row that draws it comes on screen or
/// after it left the window, never because the cache evicted its picture while its row stayed.
struct HomeResolveWindowTests {
  static let pictures = (0..<6).map { "https://example.com/\($0).jpg" }

  static func posts() throws -> (HomeMaterializer, [HomePost]) {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let events = pictures.enumerated().map { note(alice, 100 + Int64($0.offset), "\($0.element)") }
    _ = home.start(events, context: [profile(alice, 50, nip05: "")], cut: false)
    return (home, try events.map { try #require(home.post($0.id)) })
  }

  static func ready(_ url: String, _ use: ImageUse) -> Bool { url == avatar }

  @Test func aDeliveredPictureIsNotAskedForAgainWhileItsRowStays() throws {
    let (_, posts) = try Self.posts()
    var window = HomeResolveWindow()
    let first = window.jobs(visible: [posts[0]], ahead: Array(posts[1...]), ready: Self.ready, loadable: { _ in true })
    #expect(first.visible == [.image(Self.pictures[0], .media)])
    #expect(first.ahead == Self.pictures.dropFirst().map { .image($0, .media) })
    window.received(Self.pictures.map { .image($0, .media) })
    // Every picture was evicted again (none is ready): still nothing to ask for.
    let again = window.jobs(visible: [posts[0]], ahead: Array(posts[1...]), ready: Self.ready, loadable: { _ in true })
    #expect(again.visible.isEmpty && again.ahead.isEmpty)
  }

  @Test func aRowThatComesOnScreenAsksAgainForWhatWasEvicted() throws {
    let (_, posts) = try Self.posts()
    var window = HomeResolveWindow()
    _ = window.jobs(visible: [posts[0]], ahead: Array(posts[1...]), ready: Self.ready, loadable: { _ in true })
    window.received(Self.pictures.map { .image($0, .media) })
    let scrolled = window.jobs(
      visible: [posts[0], posts[1]], ahead: Array(posts[2...]), ready: Self.ready, loadable: { _ in true })
    #expect(scrolled.visible == [.image(Self.pictures[1], .media)])
    #expect(scrolled.ahead.isEmpty)
  }

  /// The server of an address learns who looks at whom, so it is asked only for rows somebody sees.
  @Test func anAddressIsCheckedOnScreenOnly() throws {
    var home = HomeMaterializer(authors: [alice.publicKey])
    let event = note(alice, 100, "hello")
    _ = home.start([event], context: [profile(alice, 50, nip05: "alice@example.com")], cut: false)
    let post = try #require(home.post(event.id))
    let check = ResolveJob.nip05(alice.publicKey, address: alicesAddress)
    var window = HomeResolveWindow()
    let near = window.jobs(visible: [], ahead: [post], ready: Self.ready, loadable: { _ in true })
    #expect(near.ahead.isEmpty)
    #expect(window.jobs(visible: [post], ahead: [], ready: Self.ready, loadable: { _ in true }).visible == [check])
  }

  @Test func aRowThatLeftTheWindowAsksAgainWhenItComesBack() throws {
    let (_, posts) = try Self.posts()
    var window = HomeResolveWindow()
    _ = window.jobs(visible: [posts[0]], ahead: [posts[1]], ready: Self.ready, loadable: { _ in true })
    window.received([.image(Self.pictures[1], .media)])
    _ = window.jobs(visible: [posts[0]], ahead: [], ready: Self.ready, loadable: { _ in true })
    let back = window.jobs(visible: [posts[0]], ahead: [posts[1]], ready: Self.ready, loadable: { _ in true })
    #expect(back.ahead == [.image(Self.pictures[1], .media)])
  }
}
