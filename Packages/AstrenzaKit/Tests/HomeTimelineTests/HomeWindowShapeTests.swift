import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "window-alice")
private let bob = TestSigner(label: "window-bob")

private func note(_ signer: TestSigner, _ second: Int64, _ content: String = "", tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content.isEmpty ? "note \(second)" : content)
}

private func reply(_ signer: TestSigner, _ second: Int64, to parent: Event) -> Event {
  note(signer, second, "reply \(second)", tags: [["e", parent.id.hex, "", "reply"]])
}

private func deletion(_ signer: TestSigner, _ second: Int64, of ids: [EventID]) -> Event {
  signer.sign(createdAt: second, kind: 5, tags: ids.map { ["e", $0.hex] }, content: "")
}

private func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

/// The window's shape (decision 0005, section 6) in the materializer: one stretch from the first page as today, or the
/// top stretch, one span and the lower stretch from a window read; the read cursors apart from the accepted bounds; and
/// where a stored post lands against them.
struct HomeWindowShapeTests {
  /// A window read: newest page 1000...960, lower stretch 500...460, the span counted between them.
  struct SpanWindow {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let newest = stride(from: 1000, through: 960, by: -10).map { note(alice, Int64($0)) }
    let around = stride(from: 500, through: 460, by: -10).map { note(bob, Int64($0)) }

    init(tailUnloaded: Bool = false) {
      home.start(HomeWindowRead(newest: newest, around: around, spanTotal: 7, tailUnloaded: tailUnloaded))
    }
  }

  @Test func theFirstPageIsOneStretchWhoseLowerCursorIsItsOldestPost() {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let page = [note(alice, 300), note(bob, 200), note(alice, 100)]
    _ = home.start(page, cut: true)
    #expect(home.shape.span == nil && home.shape.lower == nil)
    #expect(home.shape.top.upper == nil)
    #expect(home.shape.top.lower == order(page[2]))
    #expect(home.shape.lowest == home.shape.top)
    #expect(home.shape.tail.state == .unloaded && home.closed)
    #expect(home.shape.tail.appendFloor == nil)
  }

  /// A first page whose oldest posts their authors deleted moves the cursor past them; the accepted bounds stay at
  /// the oldest post shown.
  @Test(arguments: [nil, HomeWindowMutant.cursorFollowsAccepted])
  func aPageOfAuthorDeletedPostsAdvancesTheCursorNotTheBounds(mutant: HomeWindowMutant?) {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    home.windowMutant = mutant
    let shown = note(alice, 300)
    let gone = [note(bob, 200), note(bob, 100)]
    _ = home.start([shown] + gone, context: [deletion(bob, 400, of: gone.map(\.id))], cut: true)
    #expect(home.order == [order(shown)])
    #expect(home.oldestAccepted == order(shown) && home.newestAccepted == order(shown))
    if mutant == nil {
      #expect(home.shape.top.lower == order(gone[1]))
    } else {
      #expect(home.shape.top.lower == order(shown))
    }
  }

  /// The tail faces the oldest accepted post, not the cursor past it: a post between them is appended at once, also
  /// while the tail is unloaded, whose next read starts below the cursor and would never find it.
  @Test(arguments: [false, true])
  func aPostBetweenTheOldestShownAndTheCursorLandsInTheTail(cut: Bool) {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let gone = note(bob, 100)
    _ = home.start([note(alice, 300), gone], context: [deletion(bob, 400, of: [gone.id])], cut: cut)
    #expect(home.shape.top.lower == order(gone))
    let between = note(alice, 200)
    let update = home.ingest([between])
    #expect(update.late.isEmpty)
    #expect(update.appended == [between.id] && !update.tailTouched)
    #expect(home.shape.top.lower == order(gone) && home.closed == cut)
  }

  /// A page of only author-deleted posts read below an unloaded tail moves the tail's cursor, so the next read starts
  /// below them; nothing is accepted.
  @Test(arguments: [nil, HomeWindowMutant.cursorFollowsAccepted])
  func aTailPageOfOnlyAuthorDeletedPostsAdvances(mutant: HomeWindowMutant?) {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    home.windowMutant = mutant
    let first = note(alice, 300)
    _ = home.start([first], cut: true)
    let gone = [note(bob, 200), note(bob, 150)]
    _ = home.ingest([], context: [deletion(bob, 400, of: gone.map(\.id))])
    let began1 = home.beginRead(of: .tail)
    #expect(began1)
    let update = home.applyRead(of: .tail, page: gone, reachedEnd: false)
    #expect(update.loaded.isEmpty && home.order == [order(first)])
    #expect(home.oldestAccepted == order(first))
    #expect(home.shape.tail.state == .unloaded)
    if mutant == nil {
      #expect(home.shape.top.lower == order(gone[1]))
    } else {
      #expect(home.shape.top.lower == order(first))
    }
  }

  /// A profile's "Posts" tab leaves replies out, yet a page of only replies moves its cursor past them.
  @Test(arguments: [nil, HomeWindowMutant.cursorFollowsAccepted])
  func aPostsTabPageOfOnlyRepliesAdvances(mutant: HomeWindowMutant?) {
    var posts = HomeMaterializer(authors: [alice.publicKey], includesReplies: false)
    posts.windowMutant = mutant
    let parent = note(bob, 50)
    let first = note(alice, 300)
    _ = posts.start([first], cut: true)
    let replies = [reply(alice, 200, to: parent), reply(alice, 100, to: parent)]
    let began2 = posts.beginRead(of: .tail)
    #expect(began2)
    #expect(posts.applyRead(of: .tail, page: replies, reachedEnd: false).loaded.isEmpty)
    #expect(posts.order == [order(first)])
    #expect(posts.shape.top.lower == (mutant == nil ? order(replies[1]) : order(first)))
    var onlyReplies = HomeMaterializer(authors: [alice.publicKey], includesReplies: false)
    onlyReplies.windowMutant = mutant
    _ = onlyReplies.start(replies, cut: true)
    #expect(onlyReplies.order.isEmpty)
    #expect(onlyReplies.shape.top.lower == (mutant == nil ? order(replies[1]) : nil))
  }

  /// The lowest stretch's lower cursor is at or below the oldest accepted post, through pages, appends, reads and
  /// deletions.
  @Test func theLowestCursorStaysAtOrBelowTheOldestAcceptedPost() {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey], rowCap: 7)
    let page = [note(alice, 900), note(bob, 800), note(bob, 700)]
    _ = home.start(page, context: [deletion(bob, 950, of: [page[2].id])], cut: false)
    func holds() -> Bool {
      guard let oldest = home.oldestAccepted, let cursor = home.shape.lowest.lower else { return false }
      return !(cursor < oldest)
    }
    #expect(holds() && home.shape.top.lower == order(page[2]))
    let appended = [note(alice, 600), note(bob, 500), note(alice, 400)]
    #expect(home.ingest(appended + [note(alice, 750)]).appended.count == 4)
    #expect(holds() && home.shape.top.lower == order(appended[2]))
    let last = note(alice, 300)
    _ = home.ingest([last, note(alice, 200)])
    #expect(home.closed && holds() && home.shape.top.lower == order(last))
    _ = home.ingest([deletion(alice, 990, of: [last.id])])
    #expect(holds())
    let began3 = home.beginRead(of: .tail)
    #expect(began3)
    let read = [note(bob, 250), note(bob, 240)]
    #expect(home.applyRead(of: .tail, page: read, reachedEnd: true).loaded == read.map(\.id))
    #expect(holds() && home.shape.top.lower == order(read[1]) && home.shape.tail.state == .exhausted)
  }

  @Test func aWindowReadMakesTheTopStretchOneSpanAndTheLowerStretch() {
    let window = SpanWindow(tailUnloaded: true)
    let (home, newest, around) = (window.home, window.newest, window.around)
    #expect(home.shape.top.upper == nil)
    #expect(home.shape.top.lower == order(newest[4]))
    #expect(home.shape.span?.total == 7 && home.shape.span?.read == nil)
    #expect(home.shape.lower?.upper == order(around[0]) && home.shape.lower?.lower == order(around[4]))
    #expect(home.shape.lowest == home.shape.lower)
    #expect(home.closed)
    #expect(home.order == (newest + around).map(order))
    #expect(home.newestAccepted == order(newest[0]) && home.oldestAccepted == order(around[4]))
  }

  /// A window read whose pages touch (nothing counted between them) or that has no lower page is one stretch, and
  /// accepts every post it read, past the row cap.
  @Test func aWindowReadWithNothingBetweenIsOneStretchPastTheRowCap() {
    var home = HomeMaterializer(authors: [alice.publicKey], rowCap: 3)
    let newest = [note(alice, 900), note(alice, 800)]
    let around = [note(alice, 700), note(alice, 600), note(alice, 500)]
    let rows = home.start(HomeWindowRead(newest: newest, around: around, spanTotal: 0, tailUnloaded: false))
    #expect(rows == (newest + around).map { .post($0.id) })
    #expect(home.shape.span == nil && home.shape.lower == nil && home.shape.top.lower == order(around[2]))
    var alone = HomeMaterializer(authors: [alice.publicKey])
    alone.start(HomeWindowRead(newest: newest, spanTotal: 4, tailUnloaded: true))
    #expect(alone.shape.span == nil && alone.shape.top.lower == order(newest[1]))
  }

  /// Against the shape: newer than the top's live edge is a top insert; inside a stretch (its read cursors included) a
  /// late insert; strictly inside the span no row (the counts are read again); below the lowest stretch appended
  /// while the tail is exhausted.
  @Test func postsLandByPart() {
    var home = SpanWindow().home
    let top = note(bob, 1100)
    let inTop = note(bob, 965)
    let inSpan = [note(bob, 900), note(alice, 501)]
    let inLower = note(alice, 470)
    let below = note(alice, 300)
    let update = home.ingest([top, inTop, inLower, below] + inSpan)
    #expect(update.top == [top.id])
    #expect(update.late == [inTop.id, inLower.id])
    #expect(update.appended == [below.id])
    #expect(update.spanTouched && !update.tailTouched)
    #expect(inSpan.allSatisfy { home.post($0.id) == nil })
    #expect(home.shape.span?.read == nil && home.shape.span?.total == 7)
    #expect(home.shape.lower?.lower == order(below))
  }

  /// Ties at a cursor's second go by id bytes: a post at the top stretch's lower cursor's second lands in the stretch
  /// when its id sorts before the cursor's, else in the span.
  @Test func tiesAtACursorGoByIDBytes() {
    let tied = (0..<6).map { note(alice, 960, "tied \($0)") }.sorted { $0.id < $1.id }
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    home.start(
      HomeWindowRead(
        newest: [note(bob, 1000), tied[2]], around: [note(bob, 500)], spanTotal: 3, tailUnloaded: false))
    #expect(home.shape.top.lower == order(tied[2]))
    let update = home.ingest([tied[0], tied[1], tied[3], tied[4]])
    #expect(update.late == [tied[0].id, tied[1].id])
    #expect(update.spanTouched && home.post(tied[3].id) == nil && home.post(tied[4].id) == nil)
  }

  /// A deletion naming a post the window does not hold, while a span exists, reads the span's counts again and is kept,
  /// so the post stays out when a read brings it; without a span it touches nothing.
  @Test func aDeletionOfAPostNotHeldTouchesTheSpanAndIsKept() {
    var home = SpanWindow().home
    let gone = note(bob, 800)
    let update = home.ingest([deletion(bob, 1200, of: [gone.id])])
    #expect(update.spanTouched && update.isEmpty)
    let began4 = home.beginRead(of: .span, end: .newer)
    #expect(began4)
    let loaded = home.applyRead(of: .span, page: [gone, note(alice, 790)], reachedEnd: false, remaining: 2)
    #expect(loaded.loaded.count == 1 && home.isRemoved(gone.id))
    var flat = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = flat.start([note(alice, 900)], cut: false)
    #expect(!flat.ingest([deletion(bob, 1200, of: [gone.id])]).spanTouched)
  }

  /// Appends stop at the row cap: the post that would pass it closes the tail (the gap row) with no row, the cursor
  /// stays at the last post appended, and later older posts get no row either.
  @Test func appendsStopAtTheRowCapIntoAnUnloadedTail() {
    var home = HomeMaterializer(authors: [alice.publicKey], rowCap: 3)
    _ = home.start([note(alice, 900), note(alice, 800)], cut: false)
    let last = note(alice, 700)
    let over = note(alice, 600)
    let update = home.ingest([last, over])
    #expect(update.appended == [last.id] && update.appendsGap && update.tailTouched)
    #expect(home.closed && home.post(over.id) == nil && home.shape.top.lower == order(last))
    let later = home.ingest([note(alice, 500)])
    #expect(later.tailTouched && later.isEmpty && home.order.count == 3)
  }

  /// The append floor: with none, appends are accepted down to any time; with one, a post below it gets no row and
  /// leaves the tail as it is, until a read lowers the floor. The read brings what arrived meanwhile above its own
  /// floor, and posts below that wait on.
  @Test func aPostBelowTheAppendFloorWaitsForTheReadThatLowersIt() {
    var open = HomeMaterializer(authors: [alice.publicKey])
    _ = open.start([note(alice, 900)], cut: false)
    #expect(open.ingest([note(alice, 10)]).appended.count == 1)
    let beganOpen = open.beginRead(of: .tail, floor: 5)
    #expect(!beganOpen, "nothing below an exhausted tail without a floor is unread")
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([note(alice, 900)], cut: false)
    home.setAppendFloor(500)
    let (above, under) = (note(alice, 500), note(alice, 499))
    let update = home.ingest([above, under])
    #expect(update.appended == [above.id] && !update.appendsGap && update.tailTouched)
    #expect(!home.closed && home.post(under.id) == nil)
    let beganSame = home.beginRead(of: .tail, floor: 500)
    let began = home.beginRead(of: .tail, floor: 300)
    #expect(!beganSame && began)
    let (parked, older) = (note(alice, 400), note(alice, 299))
    #expect(home.ingest([parked, older]).isEmpty)
    let loaded = home.applyRead(of: .tail, page: [under], reachedEnd: true)
    #expect(loaded.loaded == [under.id, parked.id])
    #expect(!home.closed && home.shape.tail.appendFloor == 300 && home.post(older.id) == nil)
    let last = note(alice, 300)
    #expect(home.ingest([last]).appended == [last.id])
  }

  /// A read starts only on a part that is unloaded and not already being read.
  @Test func aReadStartsOnlyOnAnUnloadedPartNotBeingRead() {
    var flat = HomeMaterializer(authors: [alice.publicKey])
    _ = flat.start([note(alice, 900)], cut: false)
    let began5 = flat.beginRead(of: .span)
    let began6 = flat.beginRead(of: .tail)
    #expect(!began5 && !began6)
    var home = SpanWindow(tailUnloaded: true).home
    #expect(home.shape.span?.read == nil && home.shape.tail.read == nil)
    let began7 = home.beginRead(of: .span, end: .older)
    let began8 = home.beginRead(of: .span, end: .newer)
    #expect(began7 && !began8)
    #expect(home.shape.span?.read?.end == .older)
    let began9 = home.beginRead(of: .tail, end: .older)
    #expect(began9 && home.shape.tail.read?.end == .newer)
    let began10 = home.beginRead(of: .tail)
    #expect(!began10)
  }

  /// A span read loads from either end and moves only that end's cursor; a count of 0 after it merges the stretches.
  @Test func spanReadsLoadEitherEndUntilTheStretchesMerge() {
    let window = SpanWindow()
    var home = window.home
    let around = window.around
    let newer = [note(alice, 900), note(alice, 890)]
    let began11 = home.beginRead(of: .span, end: .newer)
    #expect(began11)
    #expect(home.applyRead(of: .span, page: newer, reachedEnd: false, remaining: 5).loaded == newer.map(\.id))
    #expect(home.shape.top.lower == order(newer[1]) && home.shape.span?.total == 5)
    #expect(home.shape.lower?.upper == order(around[0]))
    let older = [note(bob, 520), note(bob, 510)]
    let began12 = home.beginRead(of: .span, end: .older)
    #expect(began12)
    #expect(
      home.applyRead(of: .span, page: older.reversed(), reachedEnd: false, remaining: 3).loaded == older.map(\.id))
    #expect(home.shape.lower?.upper == order(older[0]) && home.shape.top.lower == order(newer[1]))
    let began13 = home.beginRead(of: .span, end: .newer)
    #expect(began13)
    let rest = [note(alice, 700), note(alice, 600), note(alice, 550)]
    #expect(home.applyRead(of: .span, page: rest, reachedEnd: true, remaining: 0).loaded == rest.map(\.id))
    #expect(home.shape.span == nil && home.shape.lower == nil && home.shape.top.lower == order(around[4]))
    #expect(home.ingest([note(bob, 650)]).late.count == 1)
  }
}
