import HomeTimeline
import NostrCrypto
import NostrKit
import Testing
import TimelineRows
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The cards and menus of a long press on somebody's picture and on a link card (docs/spec.md, "Long press").
@MainActor @Suite(.hangCap)
struct LongPressTests {
  private let alice = HomeFixtures.key(1)
  private let me = FixtureData.writerKey.publicKey
  private let backend = FakeBackend()

  private func writer(canWrite: Bool = true) throws -> AccountWriter {
    if canWrite { try backend.keys.save(FixtureData.writerKey, for: me) }
    return AccountWriter(account: me, activity: OwnActivityModel(account: me), backend: backend)
  }

  private func person(_ key: PublicKey) -> PressedPerson {
    PressedPerson(key: key, profile: HomeProfile(name: "Alice", picture: nil))
  }

  private func titles(_ groups: [[PostMenuItem]]) -> [[String]] { groups.map { $0.map(\.title) } }

  /// Everybody has the same entries, and only those that do something for this account.
  @Test func theMenuOfAPersonOffersWhatWorks() async throws {
    var opened: [PublicKey] = []
    let writer = try writer()
    await writer.mutes.load()
    func menu(_ key: PublicKey) -> [[PostMenuItem]] {
      PersonMenu.card(of: person(key), writer: writer) { opened.append($0) }
    }
    #expect(
      titles(menu(alice)) == [["Mention", "Mute @Alice", "Add to a list", "Open profile", "Share"], ["Follow"]])
    #expect(titles(menu(me)) == [["Open profile", "Share"]])
    menu(alice).first?[3].perform()
    #expect(opened == [alice])
    // For six hours.
    menu(alice).first?[1].children.first?.perform()
    #expect(writer.mutes.isMuted(alice) && writer.mutes.items.first?.until != nil)
    #expect(titles(menu(alice)).first?.prefix(3) == ["Mention", "Unmute @Alice", "Pause the mute"])
    // Nobody is unfollowed without a question.
    writer.activity.apply([
      try FixtureData.writerKey.sign(
        EventDraft(kind: 3, content: "", tags: [["p", alice.hex]], createdAt: 100))
    ])
    let unfollow = try #require(menu(alice).last?.first)
    #expect(unfollow.title == "Unfollow")
    unfollow.perform()
    #expect(writer.unfollowing?.id == alice && writer.activity.follows == [alice])
    writer.closeSheets()
    #expect(writer.unfollowing == nil)
  }

  @Test func aReadOnlyAccountIsOfferedNothingToWrite() async throws {
    let writer = try writer(canWrite: false)
    await writer.mutes.load()
    #expect(
      titles(PersonMenu.card(of: person(alice), writer: writer) { _ in }) == [["Mute @Alice", "Open profile", "Share"]])
  }

  @Test func theMenuOfALinkCardIsAboutItsPage() throws {
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    let writer = try writer()
    let page = try #require(TextLink.page(at: "https://example.com/a"))
    let menu = PostMenuItem.linkCard(page, label: "https://example.com/a", writer: writer)
    #expect(titles(menu) == [["Open link", "Open link in browser", "Copy link", "Share"]])
    menu.first?.last?.perform()
    #expect(writer.sharing?.text == "https://example.com/a")
    #expect(TextLink.page(at: "file:///etc/hosts") == nil)
  }

  /// The picture and the link card are found where they are drawn, also the small picture of who reposted, and no relay
  /// hears of a long press.
  @Test func aLongPressFindsWhatIsUnderIt() async throws {
    let list = PressedList()
    defer { list.tearDown() }
    let writer = try writer()
    let sync = FakeSync()
    await writer.attach(sync)
    list.controller.writer = writer

    for (key, row) in [(alice, list.post), (alice, list.repost), (list.bob, list.repost)] {
      #expect(try list.press(.person(PressedPerson(key: key, profile: nil)), in: row).frame != nil)
    }
    #expect(try list.press(.link("https://example.com/a"), in: list.post).radius == 8)
    // What the card reads is there by then.
    let reading = writer.glance(at: alice).begin()
    await eventually { reading.value != nil }
    #expect(await sync.queries.isEmpty)
    #expect(await sync.profileLookups.asked.isEmpty)
    #expect(await sync.noteLookups.isEmpty)
  }

  /// Under "Nothing but text" there is no picture of them, and the line that names them has their card.
  @Test func theWordsOfARepostLiftWhoReposted() throws {
    let list = PressedList()
    defer { list.tearDown() }
    list.controller.writer = try writer()
    list.show(RowLook().plain)
    let bob = PressedPerson(key: list.bob, profile: nil, second: 300)
    #expect(try list.parts(in: list.repost) == [.person(bob)])
    #expect(try list.press(.person(bob), in: list.repost).frame != nil)
  }

  /// And it writes nothing: a tap on a lifted heart is no reaction.
  @Test func aTapOnACardOpensWhatItShows() async throws {
    let list = PressedList()
    defer { list.tearDown() }
    let writer = try writer()
    list.controller.writer = writer
    var opened: [String] = []
    list.controller.openNote = TimelineOpenNote { name, _ in opened.append(name.tagValue) }
    list.controller.openAuthor = TimelineOpenAuthor { opened.append($0.hex) }
    writer.openList = { opened.append("\($0) \($1)") }

    for row in [list.post, list.repost] {
      try list.tapCard(of: list.menu(at: { _ in CGPoint(x: 4, y: 4) }, in: row))
      #expect(opened == [list.post.id.hex], "a repost opens what it reposts")
      opened = []
    }
    try list.tapCard(of: list.menu(of: .person(PressedPerson(key: list.bob, profile: nil)), in: list.repost))
    #expect(opened == [list.bob.hex])
    opened = []
    try list.tapCard(of: list.menu(at: Self.heart, in: list.post))
    #expect(opened.isEmpty && !writer.activity.isReacted(list.post.id))
    // Not carried out here: it would leave the app.
    #expect(try list.press(.link("https://example.com/a"), in: list.post).open != nil)
  }

  /// What somebody wrote when they reposted opens from every menu of the repost, also from the one of their picture, and
  /// from nothing else in the list.
  @Test func aRepostLeadsToThePostsAroundIt() throws {
    let list = PressedList()
    defer { list.tearDown() }
    let writer = try writer()
    var opened: [PersonMoment] = []
    writer.around = AroundRoutes(posts: { opened.append($0) }, home: { _ in nil })
    list.controller.writer = writer
    let bobs = try #require(PersonMoment(list.bob, nil, at: 300))
    let title = "Posts by \(bobs.name) around this time"
    func entries(_ groups: [[PostMenuItem]]) -> [PostMenuItem] {
      groups.joined().filter { $0.title.hasSuffix(" around this time") }
    }
    let (repost, post) = try (list.postMenu(of: list.repost), list.postMenu(of: list.post))
    let faces = try [list.post, list.repost].flatMap(list.parts(in:)).compactMap(\.person)
    let cards = faces.map { PersonMenu.card(of: $0, writer: writer) { _ in } }
    for groups in [repost.more, repost.whole, repost.alone, cards.joined().map(\.self)] {
      #expect(entries(groups).map(\.title) == [title])
      entries(groups).first?.perform()
    }
    #expect(opened == Array(repeating: bobs, count: 4) && faces.count == 3)
    #expect(entries(post.more + post.alone).isEmpty)
    writer.around = nil
    #expect(entries(repost.whole).isEmpty)
  }

  /// A row of Mentions offers it for everybody it tells of, and a tap on it opens the post.
  @Test func aReactionLeadsToThePostsAroundIt() throws {
    let list = PressedList(mentionsOf: me)
    defer { list.tearDown() }
    let writer = try writer()
    var opened: [String] = []
    writer.around = AroundRoutes(
      posts: { opened.append("\($0.person.hex) \($0.second)") },
      home: { second in { opened.append("home \(second)") } })
    list.controller.writer = writer
    list.controller.openNote = TimelineOpenNote { name, _ in opened.append(name.tagValue) }
    let menu = Array(list.controller.bareMenu(of: try list.onlyRow).joined())
    #expect(menu.map(\.title) == ["Posts around this time", "Home around this time"])
    for entry in menu.flatMap({ $0.children.isEmpty ? [$0] : $0.children }) { entry.perform() }
    // Alice liked the post and reposted it: her newest time is the one.
    #expect(opened == ["\(list.bob.hex) 400", "\(alice.hex) 300", "home 400"])
    opened = []
    try list.tapCard(of: list.menu(at: { _ in CGPoint(x: 4, y: 4) }, in: list.onlyRow))
    #expect(opened == [list.post.id.hex])
  }

  @Test func aTimeNobodyCanKnowLeadsNowhere() throws {
    let writer = try writer()
    writer.around = AroundRoutes(posts: { _ in }, home: { _ in {} })
    for second in [nil, -1, 0, 1_001] as [Int64?] {
      #expect(PersonMoment(alice, nil, at: second, now: 1_000) == nil)
    }
    #expect(PersonMoment(alice, nil, at: 1_000, now: 1_000) != nil)
    let liar = PressedPerson(key: alice, profile: nil, second: .max)
    #expect(titles(PersonMenu.row(of: liar, writer: writer) { _ in }) == [["Open profile"]])
  }

  /// A picture has a menu of its own, without an account too, and a tap on it opens it as one on its box does. A video has
  /// its post's.
  @Test func aPictureOffersToBeKept() throws {
    let (photo, video) = ("https://media.example.com/a.jpg", "https://media.example.com/b.mp4")
    let list = PressedList("\(photo) \(video)")
    defer { list.tearDown() }
    var opened: [MediaViewerItem] = []
    list.controller.openMedia = TimelineOpenMedia { opened.append($0) }
    #expect(
      titles(PostMenuItem.picture(photo)) == [["Copy", "Save to Photos", "Save to Files"], ["Copy address", "Share"]])
    let menu = try list.menu(where: \.isPicture, in: list.post)
    #expect((menu.identifier as? PressedCard)?.radius == HomeMediaView.cornerRadius)
    try list.tapCard(of: menu)
    #expect(opened.map(\.shown.url) == [photo] && opened.first?.media.map(\.url) == [photo, video])
    #expect(try list.parts(in: list.post).filter(\.isPicture).count == 1)
  }

  private static func heart(in cell: UICollectionViewCell) throws -> CGPoint {
    let bar = try #require(PostBarAnchorView.find(in: cell.contentView))
    let heart = bar.symbolFrame(of: .react)
    return bar.convert(CGPoint(x: heart.midX, y: heart.midY), to: cell)
  }
}

/// A post with a link and its repost, pressed without a finger.
@MainActor
private struct PressedList {
  let bob = HomeFixtures.key(2)
  let post: Event
  let repost: Event
  private let simulation: ContainerSimulation

  init(_ content: String = "see https://example.com/a") {
    post = HomeFixtures.event(HomeFixtures.key(1), 200, content: content)
    repost = HomeFixtures.event(bob, 300, kind: 6, tags: [["e", post.id.hex], ["p", post.pubkey.hex]])
    let home = HomeTimelineSource(authors: [post.pubkey, bob])
    home.start([repost, post], cut: true)
    simulation = ContainerSimulation(home: home)
  }

  /// One row: Alice liked a post of `account` and reposted it, and Bob liked it after her.
  init(mentionsOf account: PublicKey) {
    post = HomeFixtures.event(account, 100, content: "a post")
    let alice = HomeFixtures.key(1)
    let tags: [NostrKit.Tag] = [["e", post.id.hex], ["p", account.hex]]
    repost = HomeFixtures.event(alice, 300, kind: 6, tags: tags)
    let likes = [(bob, Int64(400)), (alice, 200)].map { HomeFixtures.event($0, $1, kind: 7, tags: tags, content: "+") }
    let mentions = HomeTimelineSource(mentionsOf: account, grouping: .byPost, host: .display())
    mentions.start([repost] + likes, context: [post], cut: false)
    simulation = ContainerSimulation(home: mentions)
  }

  /// The one of a list that has no other.
  var onlyRow: TimelineRowID {
    get throws {
      let rows = controller.ids.filter { $0 != HomeTimelineSource.gapRowID }
      try #require(rows.count == 1)
      return rows[0]
    }
  }

  func show(_ look: RowLook) {
    controller.update(dynamicTypeSize: .large, look: look, activation: .none)
    simulation.idle(5)
  }

  func postMenu(of row: Event) throws -> PostMenu {
    try #require(controller.menu(of: HomeTimelineSource.rowID(row.id)))
  }

  var controller: CollectionTimelineController { simulation.controller }

  func tearDown() { simulation.tearDown() }

  /// The menu of a press at a point of the row's cell.
  func menu(
    at point: (UICollectionViewCell) throws -> CGPoint, in row: Event
  ) throws -> UIContextMenuConfiguration {
    try menu(at: point, in: HomeTimelineSource.rowID(row.id))
  }

  func menu(
    at point: (UICollectionViewCell) throws -> CGPoint, in row: TimelineRowID
  ) throws -> UIContextMenuConfiguration {
    let index = try #require(controller.indexByID[row])
    let path = IndexPath(item: index, section: 0)
    let list = simulation.collectionView
    let cell = try #require(list.cellForItem(at: path))
    return try #require(
      controller.collectionView(
        list, contextMenuConfigurationForItemsAt: [path], point: cell.convert(try point(cell), to: list)))
  }

  func menu(of part: PressedPart, in row: Event) throws -> UIContextMenuConfiguration {
    try menu(where: { $0.isSame(as: part) }, in: row)
  }

  func menu(where isMeant: (PressedPart) -> Bool, in row: Event) throws -> UIContextMenuConfiguration {
    try menu(
      at: { cell in
        let anchor = try #require(Self.anchors(in: cell).first { $0.part.map(isMeant) == true })
        return anchor.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: cell)
      }, in: row)
  }

  func parts(in row: Event) throws -> [PressedPart] {
    let index = try #require(controller.indexByID[HomeTimelineSource.rowID(row.id)])
    let cell = try #require(simulation.collectionView.cellForItem(at: IndexPath(item: index, section: 0)))
    return Self.anchors(in: cell).compactMap(\.part)
  }

  func press(_ part: PressedPart, in row: Event) throws -> PressedCard {
    try #require(try menu(of: part, in: row).identifier as? PressedCard)
  }

  func tapCard(of menu: UIContextMenuConfiguration) throws {
    let animator = Committed()
    controller.collectionView(
      simulation.collectionView, willPerformPreviewActionForMenuWith: menu, animator: animator)
    #expect(animator.preferredCommitStyle == .dismiss)
  }

  private static func anchors(in view: UIView) -> [PressAnchorView] {
    ((view as? PressAnchorView).map { [$0] } ?? []) + view.subviews.flatMap(anchors)
  }
}

/// A card that is back in its place at once.
private final class Committed: NSObject, UIContextMenuInteractionCommitAnimating {
  var preferredCommitStyle = UIContextMenuInteractionCommitStyle.pop
  var previewViewController: UIViewController? { nil }

  func addAnimations(_ animations: @escaping () -> Void) { animations() }
  func addCompletion(_ completion: @escaping () -> Void) { completion() }
}

extension PressedPart {
  fileprivate var isPicture: Bool { if case .picture = self { true } else { false } }
  fileprivate var person: PressedPerson? { if case .person(let person) = self { person } else { nil } }

  fileprivate func isSame(as other: PressedPart) -> Bool {
    switch (self, other) {
    case (.person(let one), .person(let other)): one.key == other.key
    case (.link(let one), .link(let other)): one == other
    default: false
    }
  }
}
