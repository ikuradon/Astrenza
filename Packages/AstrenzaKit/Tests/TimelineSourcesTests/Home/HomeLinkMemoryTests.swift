import Foundation
import HomeTimeline
import NostrKit
import ResolverCore
import Testing

@testable import TimelineSources

/// The account's link memory (decision 0002, "Link previews"): it keeps at most `HomeLinkMemory.capacity` pages and
/// `HomeLinkMemory.sizeCapacity` picture sizes. The lists the session builds from it are the app's
/// `HomeLinkMemoryTests`.
@MainActor
struct HomeLinkMemoryTests {
  /// Past the bound, the page and the size learned first go: each kind keeps the newest it learned up to its bound.
  @Test func theMemoryKeepsTheNewestPagesAndSizesUpToItsBound() throws {
    let links = HomeLinkMemory()
    let size = try #require(PictureSize(width: 2, height: 1))
    let count = HomeLinkMemory.capacity + 1
    let sizeCount = HomeLinkMemory.sizeCapacity + 1
    links.record((0..<count).map { .preview("https://example.com/\($0)", nil) })
    links.record((0..<sizeCount).map { .pictureSize("https://img.example.com/\($0).png", size) })
    let known = links.known
    var pages: [String] = []
    var sizes: [String] = []
    for result in known {
      switch result {
      case .preview(let url, _): pages.append(url)
      case .pictureSize(let url, _): sizes.append(url)
      default: Issue.record("an unexpected result \(result)")
      }
    }
    #expect(pages == (1..<count).map { "https://example.com/\($0)" })
    #expect(sizes == (1..<sizeCount).map { "https://img.example.com/\($0).png" })
  }

  /// A size is kept for a media picture as for a link picture; one whose URL is longer than a page may name is not.
  @Test func aSizeOfALongURLIsNotKept() throws {
    let links = HomeLinkMemory()
    let size = try #require(PictureSize(width: 3, height: 2))
    let path = String(repeating: "a", count: HomeLinkMemory.maximumURLLength)
    let long = "https://media.example.com/\(path).jpg"
    let short = "https://media.example.com/a.jpg"
    links.record([.pictureSize(long, size), .pictureSize(short, size)])
    #expect(links.known == [.pictureSize(short, size)])
  }
}

/// What a launch knows from the ones before (docs/spec.md, "A post in a list").
@MainActor @Suite(.hangCap)
struct HomeLinkMemoryRelaunchTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let page = "https://example.com/page"
  let photo = "https://media.example.com/a.jpg"

  /// The device's clock.
  private final class Clock {
    var now: Int64 = 1_800_000_000
  }

  private func memory(_ clock: Clock) -> HomeLinkMemory { HomeLinkMemory { clock.now } }

  /// As the next launch reads what this one wrote.
  private func relaunched(_ links: HomeLinkMemory, _ clock: Clock) throws -> HomeLinkMemory {
    let next = memory(clock)
    next.restore(try JSONDecoder().decode(HomeLinkMemory.Kept.self, from: JSONEncoder().encode(links.kept)))
    return next
  }

  private func makeSource(
    _ posts: [Event], _ links: HomeLinkMemory, profile: Event? = nil, context: [Event] = [],
    header: ProfileHeader? = nil
  ) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = header.map { HomeTimelineSource(profile: $0, tab: .posts) } ?? HomeTimelineSource(authors: [alice])
    source.links = links
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(posts, context: [profile ?? Fix.profile(alice, 1, name: "Alice")] + context, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func shown(_ source: HomeTimelineSource, _ event: Event) -> HomePost? {
    guard case .post(let post)? = source.row(HomeTimelineSource.rowID(event.id))?.content else { return nil }
    return post
  }

  private func layout(_ source: HomeTimelineSource, _ event: Event) -> HomeRowLayout? {
    shown(source, event).map(HomeTimelineSource.layout)
  }

  @Test func aRelaunchMeasuresAKnownPictureAndCardAtTheirShape() throws {
    let clock = Clock()
    let (og, bare) = ("https://img.example.com/og.png", "https://example.com/bare")
    let posts = [
      Fix.event(alice, 100, content: "see \(page)"), Fix.event(alice, 90, content: photo),
      Fix.event(alice, 80, content: "see \(bare)"),
    ]
    let learned: [ResolveResult] = [
      .preview(page, LinkPreview(title: "T", image: og)), .preview(bare, nil),
      .pictureSize(og, try #require(PictureSize(width: 400, height: 200))),
      .pictureSize(photo, try #require(PictureSize(width: 400, height: 300))),
    ]
    let links = memory(clock)
    links.record(learned)
    let next = try relaunched(links, clock)
    #expect(next.known == links.known)
    let (source, recorder) = makeSource(posts, next)
    #expect(layout(source, posts[0])?.link == .large(aspect: 200, title: "T", description: nil))
    #expect(layout(source, posts[1])?.media == .single(aspect: 133))
    #expect(layout(source, posts[2])?.link == .plain)
    source.receive(resolved: learned)
    recorder.tick(source)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
    // What another version of the app wrote is not read.
    let other = try JSONDecoder().decode(
      HomeLinkMemory.Kept.self,
      from: Data(#"{"version":99,"pages":[],"sizes":[{"url":"\#(photo)","width":2,"height":1}]}"#.utf8))
    let empty = memory(clock)
    empty.restore(other)
    #expect(empty.known.isEmpty)
  }

  /// A page read before the app looked for its date has none, and its card stays.
  @Test func aRelaunchKnowsTheDateOfAnArticle() throws {
    let clock = Clock()
    let links = memory(clock)
    let dated = LinkPreview(title: "T", image: nil, published: 1_790_000_000)
    links.record([.preview(page, dated)])
    #expect(try relaunched(links, clock).known == [.preview(page, dated)])
    let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(links.kept)) as? [String: Any]
    var file = try #require(old)
    var pages = try #require(file["pages"] as? [[String: Any]])
    pages[0]["published"] = nil
    file["pages"] = pages
    let next = memory(clock)
    next.restore(
      try JSONDecoder().decode(HomeLinkMemory.Kept.self, from: JSONSerialization.data(withJSONObject: file)))
    #expect(next.known == [.preview(page, LinkPreview(title: "T", image: nil))])
  }

  /// What the preview server said of a picture is there at the next launch, and nobody is asked for it again. A
  /// picture that then loads without a word of its blurhash does not take it away.
  @Test func aRelaunchKnowsTheBlurhashOfAPicture() throws {
    let clock = Clock()
    let post = Fix.event(alice, 100, content: photo)
    let size = try #require(PictureSize(width: 400, height: 300))
    let facts = PictureFacts(size: size, blurhash: Blurhash("LEHV6nWB2yk8pyo0adR*.7kCMdnj"))
    let links = memory(clock)
    #expect(window(post, links).unknown == [photo])
    links.record([.facts([photo: facts]), .pictureSize(photo, size)])
    links.record([.preview(page, LinkPreview(title: "T", image: photo, imageSize: size, imageBlurhash: facts.blurhash))]
    )
    let next = try relaunched(links, clock)
    #expect(next.known == links.known && next.known.last == .facts([photo: facts]))
    let shown = window(post, next)
    #expect(shown.unknown.isEmpty && shown.wanted.contains(.image(photo, .media)))
    #expect(layout(makeSource([post], next).0, post)?.media == .single(aspect: 133))
  }

  /// After a day a page on screen is read again: the card that shows stays, the next list has the new one.
  @Test func anOldPageIsReadAgainWithoutChangingItsCard() throws {
    let clock = Clock()
    let post = Fix.event(alice, 100, content: "see \(page)")
    let first = memory(clock)
    first.record([.preview(page, LinkPreview(title: "Before", image: nil))])
    clock.now += HomeLinkMemory.secondsUntilOld - 1
    #expect(try wanted(post, relaunched(first, clock)).isEmpty)
    clock.now += 1
    let links = try relaunched(first, clock)
    let (source, recorder) = makeSource([post], links)
    #expect(wanted(post, links) == [.preview(page)])
    let before = HomeLinkCardLayout.compact(title: "Before", description: nil)
    #expect(layout(source, post)?.link == before)
    source.receive(resolved: [.preview(page, LinkPreview(title: "After", image: nil))])
    recorder.tick(source)
    #expect(layout(source, post)?.link == before && recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
    #expect(wanted(post, links).isEmpty, "it is asked for on and on")
    #expect(layout(makeSource([post], links).0, post)?.link == .compact(title: "After", description: nil))
  }

  /// A site that refuses the second time, as one that checks for robots may.
  @Test func aPageThatSaysNothingTheSecondTimeKeepsItsCard() throws {
    let clock = Clock()
    let post = Fix.event(alice, 100, content: "see \(page)")
    let links = memory(clock)
    links.record([.preview(page, LinkPreview(title: "Before", image: nil))])
    clock.now += HomeLinkMemory.secondsUntilOld
    links.record([.preview(page, nil)])
    #expect(layout(makeSource([post], links).0, post)?.link == .compact(title: "Before", description: nil))
    #expect(wanted(post, links).isEmpty, "it is asked for on and on")
  }

  /// The next launch shows at once what an address's server said, and asks again after a week, or after a day when the
  /// address pointed elsewhere. What it says then changes the mark and no height.
  @Test(arguments: [(NIP05Verdict.verified, Int64(7 * 86_400)), (.notVerified, 86_400)])
  func aRelaunchKnowsWhereAnAddressPoints(verdict: NIP05Verdict, lasts: Int64) throws {
    let clock = Clock()
    let post = Fix.event(alice, 100, content: "hello")
    let address = try #require(NIP05Address("alice@example.com"))
    let profile = Fix.event(alice, 1, kind: 0, content: #"{"name":"Alice","nip05":"alice@example.com"}"#)
    let check = ResolveJob.nip05(alice, address: address)
    let first = memory(clock)
    #expect(window(post, first, profile: profile).wanted == [check])
    first.record([.nip05(alice, address, verdict)])
    clock.now += lasts - 1
    let links = try relaunched(first, clock)
    #expect(window(post, links, profile: profile).wanted.isEmpty)
    let (source, recorder) = makeSource([post], links, profile: profile)
    #expect(shown(source, post)?.resolved.nip05 == verdict)
    var stored = ProfileHeader(author: alice)
    _ = stored.ingest([profile])
    let header = HomeTimelineSource(profile: stored, tab: .posts)
    header.links = links
    header.start([post], context: [profile], cut: false)
    SourceBatchRecorder().tick(header)
    guard case .profileHeader(let row)? = header.row(ProfileListState.headerRowID)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.header.nip05 == verdict)

    clock.now += 1
    #expect(window(post, links, profile: profile).wanted == [check])
    let other = verdict == .verified ? NIP05Verdict.notVerified : .verified
    source.receive(resolved: [.nip05(alice, address, other)])
    recorder.tick(source)
    #expect(shown(source, post)?.resolved.nip05 == other)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
    #expect(window(post, links, profile: profile).wanted.isEmpty, "it is asked for on and on")
  }

  /// The stored profiles of the people whose posts are on screen are asked for again a day after a relay last answered,
  /// on mobile data a week, also by the next launch. A profile's own list leaves that to the profile.
  @Test func theProfilesOnTheScreenAreAskedForAgainOnceTheyAreOld() throws {
    let (clock, bob) = (Clock(), Fix.key(2))
    let quoted = Fix.event(bob, 90, content: "quoted")
    let post = Fix.event(alice, 100, tags: [["q", quoted.id.hex]], content: "look")
    let first = memory(clock)
    func old(_ links: HomeLinkMemory, header: ProfileHeader? = nil) -> [PublicKey] {
      window(post, links, context: [quoted, Fix.profile(bob, 1, name: "Bob")], header: header).old
    }
    #expect(old(first) == [alice, bob], "it is not known how old they are")
    first.record([.profilesAsked([alice, bob])])
    clock.now += HomeLinkMemory.secondsUntilProfileIsOld - 1
    let links = try relaunched(first, clock)
    #expect(old(links).isEmpty)
    clock.now += 1
    #expect(old(links) == [alice, bob])
    #expect(old(links, header: ProfileHeader(author: alice)) == [bob])
    links.isOnMobileData = true
    #expect(old(links).isEmpty)
    clock.now += HomeLinkMemory.secondsUntilProfileIsOldOnMobileData
    #expect(old(links) == [alice, bob])
  }

  /// A file of a version without addresses keeps its pages.
  @Test func aFileWithoutAddressesIsStillRead() throws {
    let file = #"{"version":1,"pages":[{"url":"\#(page)","title":"T","readAt":1}],"sizes":[]}"#
    let links = memory(Clock())
    links.restore(try JSONDecoder().decode(HomeLinkMemory.Kept.self, from: Data(file.utf8)))
    #expect(links.known == [.preview(page, LinkPreview(title: "T", image: nil))])
  }

  /// The app once took every page for UTF-8. What it kept of those is asked for again, one time: a page that is garbled
  /// on its own site stays as it is.
  @Test func aGarbledTitleOfAnEarlierVersionIsAskedForOnceMore() throws {
    let (clock, fine) = (Clock(), "https://example.com/fine")
    let garbled = LinkPreview(title: "\u{FFFD}\u{FFFD}g", image: nil)
    let file = #"""
      {"version":1,"sizes":[],"pages":[{"url":"\#(page)","title":"\ufffdg","readAt":\#(clock.now)},
      {"url":"\#(page)/jis","title":"T","description":"\u001b$B3$","readAt":\#(clock.now)},
      {"url":"\#(fine)","title":"T","readAt":\#(clock.now)}]}
      """#
    let links = memory(clock)
    links.restore(try JSONDecoder().decode(HomeLinkMemory.Kept.self, from: Data(file.utf8)))
    #expect(links.known == [.preview(fine, LinkPreview(title: "T", image: nil))])
    let post = Fix.event(alice, 100, content: "see \(page)")
    #expect(wanted(post, links) == [.preview(page)])
    links.record([.preview(page, garbled)])
    let next = try relaunched(links, clock)
    #expect(next.known.contains(.preview(page, garbled)) && wanted(post, next).isEmpty, "it is asked for on and on")
  }

  /// A damaged file can say any time: the page counts as old, and the app does not crash at every launch.
  @Test func aPageReadAtAnImpossibleTimeIsOld() throws {
    let file = #"{"version":1,"pages":[{"url":"\#(page)","title":"T","readAt":\#(Int64.min)}],"sizes":[]}"#
    let links = memory(Clock())
    links.restore(try JSONDecoder().decode(HomeLinkMemory.Kept.self, from: Data(file.utf8)))
    #expect(wanted(Fix.event(alice, 100, content: "see \(page)"), links) == [.preview(page)])
  }

  /// What a list with `post` on screen asks its resolvers for.
  private func wanted(_ post: Event, _ links: HomeLinkMemory) -> [ResolveJob] { window(post, links).wanted }

  private func window(
    _ post: Event, _ links: HomeLinkMemory, profile: Event? = nil, context: [Event] = [], header: ProfileHeader? = nil
  ) -> WindowFeed {
    let (source, recorder) = makeSource([post], links, profile: profile, context: context, header: header)
    let hold = FakeHold()
    hold.window = TimelineResolveWindow(visible: [HomeTimelineSource.rowID(post.id)], ahead: [])
    source.growthHold = hold
    let feed = WindowFeed()
    source.resolverFeed = feed
    recorder.tick(source)
    return feed
  }
}

@MainActor
private final class WindowFeed: HomeResolverFeed {
  var wanted: [ResolveJob] = []
  /// Whose profile it asks for again.
  var old: [PublicKey] = []
  var unknown: [String] = []
  func send(_ input: ResolveScheduler.Input) { send(input, noteHints: [:]) }
  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) {
    guard case .window(let visible, let ahead) = input else { return }
    wanted = (visible + ahead).filter { $0.kind != .freshProfile }
    old = visible.compactMap { if case .freshProfile(let person) = $0 { person } else { nil } }
  }
  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints], unknownPictures: [String]) {
    unknown = unknownPictures
    send(input, noteHints: noteHints)
  }
}
