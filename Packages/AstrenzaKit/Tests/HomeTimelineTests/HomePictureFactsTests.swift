import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "facts-alice")
private let bob = TestSigner(label: "facts-bob")
private let page = "https://example.com/page"
private let own = "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
private let learned = "LGF5]+Yk^6#M@-5c,1J5@[or[Q6."

private func url(_ name: String) -> String { "https://media.example.com/\(name).jpg" }

private func note(_ signer: TestSigner, _ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

/// What is known of a picture before it is there gives its box the shape and the blurhash (docs/spec.md, "Preview
/// server").
struct HomePictureFactsTests {
  private func facts(_ width: Int, _ height: Int, _ hash: String? = learned) throws -> PictureFacts {
    PictureFacts(size: try #require(PictureSize(width: width, height: height)), blurhash: hash.flatMap(Blurhash.init))
  }

  private func home(_ posts: [Event]) -> HomeMaterializer {
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start(posts, cut: false)
    return home
  }

  private func layout(_ post: HomePost?) -> HomeRowLayout? { post?.rowLayout(loadable: { _ in true }) }

  private func media(_ post: HomePost?) throws -> [HomeMedia] {
    guard case .media(let media)? = post?.body else {
      Issue.record("no media")
      return []
    }
    return media
  }

  @Test func aSinglePictureTakesItsShapeAndBlurhash() throws {
    let post = note(alice, 100, url("a"))
    var home = home([post])
    #expect(home.apply([.facts([url("a"): try facts(1_600, 900), url("elsewhere"): try facts(1, 1)])]) == [post.id])
    let shown = try #require(home.post(post.id))
    let picture = try #require(try media(shown).first)
    #expect(layout(shown)?.media == .single(aspect: 178))
    #expect(shown.blurhash(of: picture)?.text == learned && shown.pictureSize(of: picture)?.width == 1_600)
    // A row grows once, and draws one blurhash: later words, the picture's own included, change nothing.
    #expect(home.apply([.facts([url("a"): try facts(900, 1_600, own)])]).isEmpty)
    #expect(home.apply([.pictureSize(url("a"), try facts(900, 1_600).size)]).isEmpty)
    #expect(home.post(post.id)?.blurhash(of: picture)?.text == learned)
    // A post that arrives later starts with them.
    let later = note(alice, 200, "again \(url("a"))")
    _ = home.ingest([later])
    #expect(layout(home.post(later.id))?.media == .single(aspect: 178))
  }

  /// What the post says of its pictures goes first. A grid only takes the blurhash, and no height with it.
  @Test func thePostsOwnWordGoesFirst() throws {
    let tags: [NostrKit.Tag] = [["imeta", "url \(url("a"))", "dim 300x200", "blurhash \(own)"]]
    let single = note(alice, 100, url("a"), tags: tags)
    let grid = note(alice, 90, "\(url("a")) \(url("b"))", tags: tags)
    var home = home([single, grid])
    let before = layout(home.post(grid.id))
    let changed = home.apply([.facts([url("a"): try facts(900, 1_600), url("b"): try facts(900, 1_600)])])
    #expect(changed == [grid.id])
    #expect(layout(home.post(single.id))?.media == .single(aspect: 150))
    let shown = try #require(home.post(grid.id))
    #expect(try media(shown).map { shown.blurhash(of: $0)?.text } == [own, learned])
    #expect(layout(shown) == before)
  }

  /// The pictures of a link card, of a quoted note and of a reposted one take them alike.
  @Test func cardsQuotesAndRepostsTakeThem() throws {
    let target = note(bob, 50, url("a"))
    let quoting = note(alice, 110, "this", tags: [["q", target.id.hex]])
    let repost = alice.sign(createdAt: 120, kind: 6, tags: [["e", target.id.hex]], content: "")
    let linking = note(alice, 100, "see \(page)")
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([quoting, repost, linking], context: [target], cut: false)
    _ = home.apply([.preview(page, LinkPreview(title: "T", image: url("og")))])
    let changed = home.apply([.facts([url("a"): try facts(1_600, 900), url("og"): try facts(1_200, 630)])])
    #expect(Set(changed) == [quoting.id, repost.id, linking.id])
    let (card, shared) = (home.post(quoting.id)?.card?.post, home.post(repost.id)?.repostedPost)
    for post in [card, shared] {
      let picture = try #require(try media(post).first)
      #expect(post?.blurhash(of: picture)?.text == learned && post?.pictureSize(of: picture)?.width == 1_600)
    }
    let link = try #require(home.post(linking.id))
    #expect(link.linkPictureBlurhash?.text == learned && link.resolved.linkPictureSize?.width == 1_200)
  }

  /// Asked about ahead: what the rows will fetch and nobody said enough about. Not a video, not what a cover hides, not
  /// a picture that is ready.
  @Test func theWindowNamesThePicturesNothingIsKnownOf() throws {
    let whole: [NostrKit.Tag] = [["imeta", "url \(url("whole"))", "dim 300x200", "blurhash \(own)"]]
    let posts = [
      note(alice, 100, url("a")), note(alice, 90, url("whole"), tags: whole),
      note(alice, 80, "\(url("whole")) \(url("b")) https://media.example.com/c.mp4", tags: whole),
      note(alice, 70, url("covered"), tags: [["content-warning", "spoiler"]]),
      note(alice, 60, url("ready"), tags: [["imeta", "url \(url("ready"))", "dim 300x200"]]),
      note(alice, 50, url("sized"), tags: [["imeta", "url \(url("sized"))", "dim 300x200"]]),
      note(alice, 40, "see \(page)"),
    ]
    var home = home(posts)
    _ = home.apply([.preview(page, LinkPreview(title: "T", image: url("og")))])
    func unknown() throws -> [String] {
      let shown = try posts.map { try #require(home.post($0.id)) }
      var window = HomeResolveWindow()
      let jobs = window.jobs(
        visible: Array(shown.prefix(2)), ahead: Array(shown.dropFirst(2)), ready: { url, _ in url.contains("ready") },
        loadable: { _ in true })
      return HomeResolveWindow.unknownPictures(of: shown, in: jobs)
    }
    #expect(try unknown() == ["a", "b", "sized", "og"].map(url))
    _ = home.apply([
      .facts(Dictionary(uniqueKeysWithValues: try ["a", "b", "sized"].map { (url($0), try facts(4, 3)) }))
    ])
    // A size without a blurhash is not all.
    _ = home.apply([.facts([url("og"): try facts(4, 3, nil)])])
    #expect(try unknown() == [url("og")])
  }
}
