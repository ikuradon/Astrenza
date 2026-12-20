import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// A serial range pager (a gap fill's): one planned REQ at a time, every piece under one page count.
struct RangePagerSerialTests {
  typealias Range = RangePagerTests

  /// Answers every fetch in the order the pager sent them, and counts the fetches in flight at once.
  static func run(_ pager: inout RangePager, _ relay: PagedRelay) -> (commands: [RangePager.Command], inFlight: Int) {
    var commands: [RangePager.Command] = []
    var pending = pager.handle(.start)
    var inFlight = 0
    while !pending.isEmpty {
      inFlight = max(inFlight, pending.filter { if case .fetch = $0 { true } else { false } }.count)
      let command = pending.removeFirst()
      commands.append(command)
      if case .fetch(let piece, let page) = command {
        let (events, outcome) = relay.answer(page)
        pending += pager.handle(.page(piece: piece, events, outcome))
      }
    }
    return (commands, inFlight)
  }

  @Test func aSerialPagerSendsOnePlannedRequestAtATime() {
    var pager = RangePager(
      relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5, limits: Range.narrow, serial: true)
    #expect(pager.pieces.count == 2)
    let started = pager.handle(.start)
    #expect(started.count == 1, "the start sends the first piece's page only")
    #expect(pager.pieces[1].status == .idle)
    pager = RangePager(
      relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5, limits: Range.narrow, serial: true)
    let run = Self.run(&pager, PagedRelay(events: Range.busyNotes + Range.sparseNotes))
    #expect(run.inFlight == 1)
    #expect(pager.status == .done)
    #expect(pager.seen == Set((Range.busyNotes + Range.sparseNotes).map(\.id)))
    let completed = run.commands.compactMap { if case .completed(let interval) = $0 { interval } else { nil } }
    #expect(completed == [CoverageInterval(relay: Range.relay, shape: Range.filter.shape, since: 0, until: 2000)])
  }

  @Test func theRangeWithoutSerialStartsEveryPiece() {
    var pager = RangePager(relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5, limits: Range.narrow)
    #expect(pager.handle(.start).count == 2)
  }

  /// The busy author's piece spends the whole count: the sparse author's piece never starts, and the range stalls on
  /// the page budget.
  @Test func serialPiecesShareOnePageCount() throws {
    var pager = RangePager(
      relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5, limits: Range.narrow, maxPages: 6,
      serial: true)
    let run = Self.run(&pager, PagedRelay(events: Range.busyNotes + Range.sparseNotes))
    #expect(pager.status == .stalled(.pageBudget))
    #expect(pager.pagesSent <= 6 + 2, "one count over both pieces (the first piece's confirmations at most beyond it)")
    let unstarted = try #require(pager.pieces.firstIndex { $0.status == .idle })
    #expect(pager.pieces[unstarted].pagesSent == 0)
    #expect(!run.commands.contains { if case .fetch(unstarted, _) = $0 { true } else { false } })
  }

  /// What the first piece leaves goes to the next: the second piece starts with the rest of the count, not a count of
  /// its own.
  @Test func theNextPieceStartsWithWhatTheFirstLeft() throws {
    var pager = RangePager(
      relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5, limits: Range.narrow, maxPages: 20,
      serial: true)
    _ = Self.run(&pager, PagedRelay(events: Range.busyNotes + Range.sparseNotes))
    #expect(pager.status == .done)
    let first = try #require(pager.pieces.first)
    #expect(pager.pieces[1].maxPages == 20 - first.pagesSent)
  }

  /// A piece whose request is skipped sends nothing, takes nothing of the count and names no author: the next piece
  /// starts with all of it.
  @Test func aSkippedPieceLeavesTheWholeCountToTheNext() throws {
    var pager = RangePager(
      relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5, limits: Range.narrow, maxPages: 6,
      serial: true)
    guard case .fetch(0, _)? = pager.handle(.start).first else {
      Issue.record("the first piece did not ask")
      return
    }
    let next = pager.skip(0)
    #expect(pager.pieces[0].status == .done && pager.pieces[0].pagesSent == 0)
    #expect(pager.pieces[0].filter.authors == [])
    guard case .fetch(1, _)? = next.first else {
      Issue.record("the next piece did not start: \(next)")
      return
    }
    #expect(pager.pieces[1].maxPages == 6)
  }

  /// A piece narrowed after its first page names only the authors kept in every later request.
  @Test func aNarrowedPieceAsksOnlyTheAuthorsKept() throws {
    var pager = RangePager(
      relay: Range.relay, filter: Range.filter, until: 2000, pageLimit: 5,
      limits: EffectiveLimits(information: RelayInformation(), learned: LearnedLimits()),
      serial: true)
    try #require(pager.pieces.count == 1)
    let relay = PagedRelay(events: Range.busyNotes + Range.sparseNotes)
    guard case .fetch(0, let first)? = pager.handle(.start).first else {
      Issue.record("the piece did not ask")
      return
    }
    let (events, outcome) = relay.answer(first)
    var pending = pager.handle(.page(piece: 0, events, outcome))
    pager.narrow(0, to: [Range.sparse.publicKey])
    var asked: [Filter] = []
    while !pending.isEmpty {
      guard case .fetch(let piece, var page) = pending.removeFirst() else { continue }
      // The request made before the narrowing goes out narrowed, as its caller sends it.
      if asked.isEmpty { page.authors = [Range.sparse.publicKey] }
      asked.append(page)
      let (events, outcome) = relay.answer(page)
      pending += pager.handle(.page(piece: piece, events, outcome))
    }
    #expect(asked.count > 1)
    #expect(asked.dropFirst().allSatisfy { $0.authors == [Range.sparse.publicKey] })
    #expect(pager.seen.isSuperset(of: Range.sparseNotes.map(\.id)))
    #expect(pager.status == .done)
  }
}
