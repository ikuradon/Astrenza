import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// A post's detail as the rows of a list (`PostThreadRows`): one batch in a frame, which leaves the opened post where it
/// is.
@MainActor
struct PostThreadRowsTests {
  private static let alice = TestSigner(label: "rows-alice")
  private static let bob = TestSigner(label: "rows-bob")

  /// Where the list shows the opened post: `screens` below the visible area, and points below its top; and other rows.
  @MainActor final class Placement: TimelineRowPlacement {
    var offset: CGFloat?
    var others: [TimelineRowID: CGFloat] = [:]
    func rulerOffset(of id: TimelineRowID) -> CGFloat? { others[id] ?? offset }
    func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool { true }
  }

  /// A detail over a store, whose frames the test runs.
  @MainActor final class Detail {
    let store: PostThreadSourceTests.SharedStore
    let source = PostThreadSource()
    let rows: PostThreadRows
    let hold = FakeHold()
    let frames = ManualFrameDriver()
    let placement = Placement()
    private let feed: PostThreadFeed
    private let opened: EventID
    private(set) var batches: [TimelineApplyBatch] = []

    init(_ opened: Event, _ others: [Event] = []) async throws {
      store = PostThreadSourceTests.SharedStore([opened] + others)
      feed = PostThreadFeed(store: store)
      self.opened = opened.id
      rows = PostThreadRows(source, host: .manual(frames))
      rows.addApplyObserver { [weak self] in self?.batches.append($0) }
      rows.growthHold = hold
      rows.rowPlacement = placement
      try await take()
    }

    func take(_ events: [Event] = []) async throws {
      try await arrive(events)
      rows.tick(now: 1)
    }

    /// They are stored and read, and no frame came since.
    func arrive(_ events: [Event]) async throws {
      store.add(events)
      source.take(try await feed.read(.id(opened)))
    }

    /// The user moved the list, which shows the post `offset` points below its top now.
    func moved(offset: CGFloat, screens: Double) {
      rows.didRestore()
      rows.restoredReferenceEnded(.touch)
      (placement.offset, hold.distance) = (offset, screens - 1)
    }
  }

  private func note(
    _ second: Int64, _ content: String? = nil, to parent: Event? = nil, root: Event? = nil,
    by signer: TestSigner = alice
  ) -> Event {
    let root = root ?? parent
    var tags: [NostrKit.Tag] = root.map { [["e", $0.id.hex, "", "root"]] } ?? []
    if let parent, parent.id != root?.id { tags.append(["e", parent.id.hex, "", "reply"]) }
    return signer.sign(createdAt: second, kind: 1, tags: tags, content: content ?? "note \(second)")
  }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  /// The post opens at the top edge and is held there. Once the user moved the list it stays where they left it, in the
  /// upper half of the screen; further down the list keeps its top row, as Home does.
  @Test func theOpenedPostStaysWhereItIsWhileOthersArrive() async throws {
    let root = note(100)
    let opened = note(200, to: root, by: Self.bob)
    let detail = try await Detail(opened)
    #expect(detail.rows.pendingRestore == TimelineAnchor(rowID: row(opened), offset: 0))
    #expect(detail.rows.pendingRestoreHolds)

    detail.moved(offset: 90, screens: 0.2)
    try await detail.take([root])
    #expect(detail.rows.pendingRestore == TimelineAnchor(rowID: row(opened), offset: 90))
    #expect(!detail.rows.pendingRestoreHolds)

    detail.moved(offset: 500, screens: 0.8)
    try await detail.take([note(300, to: opened, root: root)])
    #expect(detail.batches.count == 3 && detail.rows.pendingRestore == nil)
  }

  /// A row's height is measured again only when something changed it: the list draws the others without a layout.
  @Test func aNameKeepsARowsHeightAndAMissingPostThatArrivesDoesNot() async throws {
    let opened = note(100)
    let gone = note(200, to: opened, by: Self.bob)
    let nested = note(300, to: gone, root: opened)
    let detail = try await Detail(opened, [nested])
    try await detail.take([Self.alice.sign(createdAt: 10, kind: 0, content: #"{"name":"Alice"}"#)])
    var last = try #require(detail.batches.last)
    #expect(last.updatedIDs == [row(opened), row(nested)])
    #expect(Set(last.heightChanges.keys) == [row(opened)], "the opened post is always measured")

    try await detail.take([gone])
    last = try #require(detail.batches.last)
    #expect(last.updatedIDs.contains(row(gone)) && last.heightChanges.keys.contains(row(gone)))
    #expect(last.insertedIDs.isEmpty && last.removedIDs.isEmpty)
  }

  /// A missing post that arrives may belong elsewhere: its rows leave and come in again in one batch, and nothing
  /// applies while the list decelerates.
  @Test func aReplyThatChangesItsPlaceWaitsForTheListToRest() async throws {
    let opened = note(100)
    let gone = note(200, to: opened)
    let (nested, other) = (note(300, to: gone, root: opened), note(250, to: opened))
    let detail = try await Detail(opened, [nested, other])
    #expect(detail.rows.rowIDs.dropFirst(3).dropLast() == [row(other), row(gone), row(nested)])
    detail.hold.decelerating = true
    try await detail.take([gone])
    #expect(detail.batches.count == 1 && detail.rows.hasUnappliedChanges)
    detail.hold.decelerating = false
    detail.rows.tick(now: 2)
    let batch = try #require(detail.batches.last)
    #expect(batch.rowIDs.dropFirst(3).dropLast() == [row(gone), row(nested), row(other)])
    #expect(Set(batch.insertedIDs) == Set(batch.removedIDs) && !batch.insertedIDs.isEmpty)
    detail.rows.tick(now: 3)
    #expect(detail.batches.count == 2, "a frame without a change sends nothing")
  }

  /// The reply at the top edge stays there when the post it answers arrives and has its place far above; with the
  /// reactions at the top edge, the reply under them stays, wherever others come in.
  @Test func theReplyBeingReadStaysWhenThePostItAnswersArrives() async throws {
    let opened = note(100)
    let others = (0..<12).map { note(200 + Int64($0), to: opened) }
    let gone = note(150, to: opened)
    let read = note(400, to: gone, root: opened)
    for isRead in [true, false] {
      let detail = try await Detail(opened, others + [read])
      detail.moved(offset: -3_000, screens: -4)
      detail.placement.others = [row(read): -8, row(gone): -80, row(others[0]): 40]
      detail.rows.readingAnchor = TimelineAnchor(rowID: isRead ? row(read) : PostThreadRows.reactionsID, offset: -8)
      try await detail.take([gone])
      #expect(detail.rows.rowIDs.dropFirst(3).prefix(3) == [row(gone), row(read), row(others[0])])
      let kept =
        isRead ? TimelineAnchor(rowID: row(read), offset: -8) : TimelineAnchor(rowID: row(others[0]), offset: 40)
      #expect(detail.rows.pendingRestore == kept && !detail.rows.pendingRestoreHolds)
    }
  }

  /// Up to three parents show; from the fourth on, those above the nearest two collapse until a tap shows them.
  @Test func fourParentsCollapseUntilATapShowsThem() async throws {
    var chain = [note(100)]
    for second in 1...4 { chain.append(note(100 + Int64(second), to: chain.last, root: chain.first)) }
    let opened = try #require(chain.last)
    let detail = try await Detail(opened, chain)
    #expect(detail.rows.rowIDs.prefix(4) == [PostThreadRows.earlierID, row(chain[2]), row(chain[3]), row(opened)])
    detail.rows.perform(.conversation(.showEarlier))
    detail.rows.tick(now: 2)
    #expect(detail.rows.rowIDs.prefix(5) == chain.map(row)[...])
  }

  /// Who scrolled up to the posts above goes on reading there while the start of the conversation arrives bit by bit:
  /// only what was never on the screen collapses.
  @Test func aParentThatWasOnTheScreenDoesNotCollapse() async throws {
    var chain = [note(100)]
    for second in 1...6 { chain.append(note(100 + Int64(second), to: chain.last, root: chain.first)) }
    let opened = try #require(chain.last)
    // Without the start of the conversation, which would have its place on top at once.
    let detail = try await Detail(opened, [chain[4], chain[5]])
    #expect(detail.rows.rowIDs.prefix(4) == chain[3...].map(row)[...])
    // The place of the fourth is at the top edge, and its post arrives.
    detail.moved(offset: 700, screens: 1.2)
    detail.placement.others = [row(chain[3]): -20, row(chain[4]): 40, row(chain[5]): 300]
    detail.rows.readingAnchor = TimelineAnchor(rowID: row(chain[3]), offset: -20)
    try await detail.take([chain[3]])
    #expect(detail.rows.rowIDs.prefix(5) == chain[2...].map(row)[...], "one alone does not collapse")
    try await detail.take([chain[2]])
    #expect(detail.rows.rowIDs.prefix(5) == [PostThreadRows.earlierID] + chain[3...].map(row))
    #expect(detail.rows.row(PostThreadRows.earlierID)?.threadRow == .earlier(count: 2))
  }

  /// The words under a quote in an answer are read, with the top of the answer above the screen, when the quoted post
  /// arrives: its card grows once the answer left the screen, or at the next pull. With that top on the screen it grows at
  /// once.
  @Test(arguments: [true, false]) func aQuoteWaitsWhileTheWordsUnderItAreRead(byPull: Bool) async throws {
    let quoted = note(50, "quoted", by: Self.bob)
    let opened = note(90)
    let answer = note(100, "before \(try NostrURI.uri(for: .note(quoted.id))) after", to: opened)
    let detail = try await Detail(opened, [answer])
    func isSmall() -> Bool {
      detail.rows.row(row(answer))?.threadRow?.post.map(HomeTimelineSource.layout)?.quote == .small
    }
    detail.hold.rowsOnScreen = [row(answer)]
    detail.moved(offset: -300, screens: -0.5)
    try await detail.take([quoted])
    #expect(isSmall())
    detail.placement.offset = 20
    detail.rows.tick(now: 2)
    #expect(isSmall())
    if byPull {
      detail.rows.refreshAction = { _ in true }
      detail.rows.refresh()
    } else {
      detail.hold.rowsOnScreen = []
    }
    detail.rows.tick(now: 3)
    #expect(!isSmall() && detail.batches.last?.heightChanges.keys.contains(row(answer)) == true)

    let again = try await Detail(opened, [answer])
    again.hold.rowsOnScreen = [row(answer)]
    try await again.take([quoted])
    #expect(again.rows.row(row(answer))?.threadRow?.post?.quotedPost != nil)
  }

  /// The frames rest under an opened post while nothing comes, and a reply that arrives wakes them before the next one.
  @Test func framesRestUntilAReplyArrives() async throws {
    let opened = note(100)
    let detail = try await Detail(opened)
    detail.rows.didRestore()
    detail.rows.start()
    for frame in 1...FrameRest.quietTicks { detail.frames.fire(at: Double(frame) / 60) }
    #expect(detail.frames.isResting)
    try await detail.arrive([note(200, to: opened)])
    #expect(!detail.frames.isResting)
    detail.frames.fire(at: 1)
    #expect(detail.rows.rowIDs.contains(row(note(200, to: opened))))
  }

  /// "Replying to" names the person, by their stored profile when the post itself is not there.
  @Test func aReplyFarFromItsParentNamesWhomItAnswers() async throws {
    let opened = note(100)
    let first = note(200, to: opened, by: Self.bob)
    let between = note(300, to: first, root: opened)
    let second = note(400, to: first, root: opened)
    let detail = try await Detail(
      opened, [first, between, second, Self.bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob"}"#)])
    let places = detail.rows.rowIDs.compactMap { detail.rows.row($0)?.threadRow?.place }
    #expect(places.filter(\.entry.saysWhom).map(\.post?.answered?.name) == ["Bob"])
  }

  /// The number of replies is the least there are while a relay is asked, when one has more or when one said nothing. A
  /// place of a missing reply is none.
  @Test func theRepliesAreCountedAndSayWhenThereMayBeMore() async throws {
    let opened = note(100)
    let gone = note(200, to: opened, by: Self.bob)
    let detail = try await Detail(opened, [note(300, to: gone, root: opened), note(250, to: opened)])
    func replies() -> PostThreadReplies? {
      guard case .replies(let replies)? = detail.rows.row(PostThreadRows.repliesID)?.threadRow else { return nil }
      return replies
    }
    #expect(replies()?.count == 2 && replies()?.isAtLeast == true)
    detail.source.reactions.counted.replies = 40
    detail.rows.status = .more
    detail.rows.tick(now: 2)
    #expect(replies()?.count == 40 && replies()?.isAtLeast == true)
    detail.rows.status = .complete
    detail.rows.tick(now: 3)
    #expect(replies()?.count == 2 && replies()?.isAtLeast == false)
  }
}
