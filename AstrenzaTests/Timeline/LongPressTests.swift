import HomeTimeline
import NostrCrypto
import NostrKit
import Testing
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

  var controller: CollectionTimelineController { simulation.controller }

  func tearDown() { simulation.tearDown() }

  /// The menu of a press at a point of the row's cell.
  func menu(
    at point: (UICollectionViewCell) throws -> CGPoint, in row: Event
  ) throws -> UIContextMenuConfiguration {
    let index = try #require(controller.indexByID[HomeTimelineSource.rowID(row.id)])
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

  fileprivate func isSame(as other: PressedPart) -> Bool {
    switch (self, other) {
    case (.person(let one), .person(let other)): one.key == other.key
    case (.link(let one), .link(let other)): one == other
    default: false
    }
  }
}
