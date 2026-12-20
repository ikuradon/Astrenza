import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "parking-alice")
private let bob = TestSigner(label: "parking-bob")
private let carol = TestSigner(label: "parking-carol")

private func note(_ signer: TestSigner, _ second: Int64, _ content: String = "", tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content.isEmpty ? "note \(second)" : content)
}

private func quote(_ signer: TestSigner, _ second: Int64, of quoted: Event) -> Event {
  note(signer, second, "quoting at \(second)", tags: [["q", quoted.id.hex]])
}

private func deletion(_ signer: TestSigner, _ second: Int64, of ids: [EventID]) -> Event {
  signer.sign(createdAt: second, kind: 5, tags: ids.map { ["e", $0.hex] }, content: "")
}

private func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

/// Which comes first: the batch the sync stored while a read ran, or the read's result.
enum ParkingArrival: CaseIterable, Sendable {
  case batchFirst
  case readFirst
}

/// Posts the sync delivers into a part while a read of it runs (decision 0005, section 6, "Arrivals while a read is
/// out"): parked with their batch's context, added with the read when it covered them and did not return them, taken
/// once when it did, dropped otherwise and all dropped when it fails.
struct HomeWindowParkingTests {
  /// Newest page 1000...960, lower stretch 500...460, the span between them; the tail unloaded below.
  private func window() -> HomeMaterializer {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let newest = stride(from: 1000, through: 960, by: -10).map { note(alice, Int64($0)) }
    let around = stride(from: 500, through: 460, by: -10).map { note(bob, Int64($0)) }
    home.start(HomeWindowRead(newest: newest, around: around, spanTotal: 9, tailUnloaded: true))
    return home
  }

  /// A post the newer end's read covered but did not return (stored after the read's page) joins with the read, its
  /// quote card showing the note its own batch brought.
  @Test(arguments: [nil, HomeWindowMutant.parkedDropped])
  func aParkedPostTheReadCoversJoinsWithItsBatchsContext(mutant: HomeWindowMutant?) {
    var home = window()
    home.windowMutant = mutant
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let quoted = note(carol, 10, "the quoted note")
    let parked = quote(bob, 900, of: quoted)
    let update = home.ingest([parked], context: [quoted])
    #expect(update.spanTouched && update.isEmpty && home.post(parked.id) == nil)
    #expect(home.shape.span?.read?.parkedIDs == [parked.id])
    let page = [note(alice, 950), note(alice, 880)]
    let applied = home.applyRead(of: .span, page: page, reachedEnd: false, remaining: 6)
    #expect(home.shape.span?.read == nil)
    if mutant == nil {
      #expect(applied.loaded == [page[0].id, parked.id, page[1].id])
      #expect(home.post(parked.id)?.card?.note?.text == "the quoted note")
    } else {
      #expect(applied.loaded == page.map(\.id) && home.post(parked.id) == nil)
    }
  }

  /// A parked post outside what the read covered is dropped: the store keeps it for the read that reaches it.
  @Test func aParkedPostOutsideTheCoveredRangeIsDropped() {
    var home = window()
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let far = note(bob, 600)
    _ = home.ingest([far])
    let applied = home.applyRead(
      of: .span, page: [note(alice, 950), note(alice, 880)], reachedEnd: false, remaining: 6)
    #expect(!applied.loaded.contains(far.id) && home.post(far.id) == nil)
    let again = home.beginRead(of: .span, end: .newer)
    #expect(again && home.shape.span?.read?.parkedIDs.isEmpty == true)
    let next = home.applyRead(of: .span, page: [far], reachedEnd: false, remaining: 5)
    #expect(next.loaded == [far.id])
  }

  /// A parked post the read returned too is taken once.
  @Test func aPostInThePageAndTheParkIsTakenOnce() {
    var home = window()
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let both = note(bob, 920)
    _ = home.ingest([both])
    let page = [note(alice, 950), both, note(alice, 880)]
    let applied = home.applyRead(of: .span, page: page, reachedEnd: false, remaining: 6)
    #expect(applied.loaded == page.map(\.id))
    #expect(home.order.filter { $0.id == both.id }.count == 1)
  }

  /// A failed read drops every parked post, and a result that arrives after it applies nothing.
  @Test func aFailedReadDropsEveryParkedPost() {
    var home = window()
    let started = home.beginRead(of: .span, end: .older)
    #expect(started)
    let parked = [note(bob, 700), note(alice, 510)]
    _ = home.ingest(parked)
    #expect(home.shape.span?.read?.parkedIDs.count == 2)
    home.failRead(of: .span)
    #expect(home.shape.span?.read == nil && home.shape.span?.total == 9)
    let late = home.applyRead(of: .span, page: parked, reachedEnd: true, remaining: 0)
    #expect(late.isEmpty && parked.allSatisfy { home.post($0.id) == nil } && home.shape.span != nil)
  }

  /// Whichever arrives first, a post stored after the read's page lands once: parked and added with the read, or,
  /// after the read applied, a late insert in the stretch the read grew.
  @Test(arguments: ParkingArrival.allCases)
  func eitherArrivalOrderLandsThePostOnce(arrival: ParkingArrival) {
    var home = window()
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let quoted = note(carol, 10, "the quoted note")
    let stored = quote(bob, 930, of: quoted)
    let page = [note(alice, 950), note(alice, 900)]
    var shown: [EventID] = []
    switch arrival {
    case .batchFirst:
      _ = home.ingest([stored], context: [quoted])
      shown = home.applyRead(of: .span, page: page, reachedEnd: false, remaining: 6).loaded
    case .readFirst:
      shown = home.applyRead(of: .span, page: page, reachedEnd: false, remaining: 6).loaded
      shown += home.ingest([stored], context: [quoted]).late
    }
    #expect(shown.filter { $0 == stored.id }.count == 1)
    #expect(home.post(stored.id)?.card?.note?.text == "the quoted note")
    #expect(home.order.map(\.id).filter { $0 == stored.id }.count == 1)
  }

  /// The older end's read covers from the lower stretch up to the newest post it returned.
  @Test func theOlderEndCoversUpToItsNewestPost() {
    var home = window()
    let started = home.beginRead(of: .span, end: .older)
    #expect(started)
    let covered = note(bob, 515)
    let above = note(bob, 700)
    _ = home.ingest([covered, above])
    let page = [note(alice, 510), note(alice, 520)]
    let applied = home.applyRead(of: .span, page: page, reachedEnd: false, remaining: 6)
    #expect(applied.loaded == [page[1].id, covered.id, page[0].id])
    #expect(home.post(above.id) == nil && home.shape.lower?.upper == order(page[1]))
  }

  /// A read that reached the far edge covered the whole part: a parked post past its last post joins, and the cursor
  /// moves past it too.
  @Test func aReadToTheFarEdgeCoversThePartAndItsCursorPassesEveryPostItLoaded() {
    var home = window()
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let past = note(bob, 520)
    _ = home.ingest([past])
    let page = [note(alice, 950), note(alice, 880)]
    let applied = home.applyRead(of: .span, page: page, reachedEnd: true, remaining: 1)
    #expect(applied.loaded == [page[0].id, page[1].id, past.id])
    #expect(home.shape.top.lower == order(past) && home.shape.span?.total == 1)
  }

  /// A deletion stored while the read runs removes its parked post when the read applies.
  @Test func aDeletionDuringTheReadKeepsItsParkedPostOut() {
    var home = window()
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let parked = note(bob, 920)
    _ = home.ingest([parked])
    _ = home.ingest([deletion(bob, 1100, of: [parked.id])])
    let applied = home.applyRead(
      of: .span, page: [note(alice, 950), note(alice, 880)], reachedEnd: false, remaining: 6)
    #expect(!applied.loaded.contains(parked.id) && home.isRemoved(parked.id))
  }

  /// Below an unloaded tail, a post arriving during the end's read parks and joins when covered; one below what the
  /// read returned is dropped.
  @Test(arguments: [nil, HomeWindowMutant.parkedDropped])
  func aTailReadTakesItsParkedPosts(mutant: HomeWindowMutant?) {
    var home = window()
    home.windowMutant = mutant
    let started = home.beginRead(of: .tail)
    #expect(started)
    let covered = note(alice, 300)
    let below = note(alice, 100)
    let update = home.ingest([covered, below])
    #expect(update.tailTouched && update.isEmpty)
    let page = [note(bob, 450), note(bob, 200)]
    let applied = home.applyRead(of: .tail, page: page, reachedEnd: false)
    #expect(home.post(below.id) == nil && home.shape.lower?.lower == order(page[1]))
    #expect(home.shape.tail.state == .unloaded && home.shape.tail.read == nil)
    if mutant == nil {
      #expect(applied.loaded == [page[0].id, covered.id, page[1].id])
    } else {
      #expect(applied.loaded == page.map(\.id))
    }
  }

  /// Without a read running nothing parks: the window's first read and the counts alone account for what arrives.
  @Test func nothingParksWithoutARead() {
    var home = window()
    #expect(home.shape.span?.read == nil && home.shape.tail.read == nil)
    let inSpan = note(bob, 800)
    let inTail = note(bob, 100)
    let update = home.ingest([inSpan, inTail])
    #expect(update.spanTouched && update.tailTouched && update.isEmpty)
    #expect(home.shape.span?.read == nil && home.shape.tail.read == nil)
    let started = home.beginRead(of: .span, end: .newer)
    #expect(started)
    let applied = home.applyRead(of: .span, page: [note(alice, 950)], reachedEnd: false, remaining: 5)
    #expect(!applied.loaded.contains(inSpan.id))
  }
}
