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
    let menu = PostMenuItem.linkCard("https://example.com/a", writer: writer)
    #expect(titles(menu) == [["Open link", "Open link in browser", "Copy link", "Share"]])
    menu.first?.last?.perform()
    #expect(writer.sharing?.text == "https://example.com/a")
    #expect(PostMenuItem.linkCard("file:///etc/hosts", writer: writer).isEmpty)
  }

  /// The picture and the link card are found where they are drawn, also the small picture of who reposted, and no relay
  /// hears of a long press.
  @Test func aLongPressFindsWhatIsUnderIt() async throws {
    let bob = HomeFixtures.key(2)
    let post = HomeFixtures.event(alice, 200, content: "see https://example.com/a")
    let repost = HomeFixtures.event(bob, 300, kind: 6, tags: [["e", post.id.hex], ["p", alice.hex]])
    let home = HomeTimelineSource(authors: [alice, bob])
    home.start([repost, post], cut: true)
    let simulation = ContainerSimulation(home: home)
    defer { simulation.tearDown() }
    let writer = try writer()
    let sync = FakeSync()
    await writer.attach(sync)
    simulation.controller.writer = writer
    let list = simulation.collectionView

    func pressed(_ part: PressedPart, in row: Event) throws -> UIContextMenuConfiguration? {
      let index = try #require(simulation.controller.indexByID[HomeTimelineSource.rowID(row.id)])
      let path = IndexPath(item: index, section: 0)
      let cell = try #require(list.cellForItem(at: path))
      let anchor = try #require(Self.anchors(in: cell).first { $0.part?.isSame(as: part) == true })
      let point = anchor.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: list)
      return simulation.controller.collectionView(list, contextMenuConfigurationForItemsAt: [path], point: point)
    }
    for (key, row) in [(alice, post), (alice, repost), (bob, repost)] {
      let menu = try #require(try pressed(.person(PressedPerson(key: key, profile: nil)), in: row))
      #expect((menu.identifier as? PartOfRow)?.person == key)
    }
    let link = try #require(try pressed(.link("https://example.com/a"), in: post))
    #expect((link.identifier as? PartOfRow)?.radius == 8)
    // What the card reads is there by then.
    let reading = writer.glance(at: alice).begin()
    await eventually { reading.value != nil }
    #expect(await sync.queries.isEmpty)
    #expect(await sync.profileLookups.asked.isEmpty)
    #expect(await sync.noteLookups.isEmpty)
  }

  private static func anchors(in view: UIView) -> [PressAnchorView] {
    ((view as? PressAnchorView).map { [$0] } ?? []) + view.subviews.flatMap(anchors)
  }
}

extension PressedPart {
  fileprivate func isSame(as other: PressedPart) -> Bool {
    switch (self, other) {
    case (.person(let one), .person(let other)): one.key == other.key
    case (.link(let one), .link(let other)): one == other
    default: false
    }
  }
}
