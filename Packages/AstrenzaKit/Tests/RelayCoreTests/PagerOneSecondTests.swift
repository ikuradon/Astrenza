import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// A range of one second (decision 0002, "Completeness"): there is no older second to confirm an empty answer, so the
/// second is asked again, and only two empty answers, or a `finish` hint, complete it.
struct PagerOneSecondTests {
  static let second: Int64 = 1_500

  static func pager(maxPages: Int = 50) -> PagerMachine {
    var filter = PagerTests.base
    filter.since = second
    return PagerMachine(relay: PagerTests.relay, filter: filter, until: second, pageLimit: 5, maxPages: maxPages)
  }

  static let empty = RequestOutcome(ends: [.eose(hints: nil)])

  @Test func anEmptySecondIsAskedAgainAndTwoEmptyAnswersCompleteIt() {
    var pager = Self.pager()
    let first = pager.handle(.start)
    let again = pager.handle(.page([], Self.empty))
    guard case .fetch(let filter)? = again.first else {
      Issue.record("one empty answer ended the second: \(again)")
      return
    }
    #expect(first.count == 1 && again.count == 1)
    #expect(filter.since == Self.second && filter.until == Self.second)
    let done = pager.handle(.page([], Self.empty))
    #expect(
      done == [
        .completed(
          CoverageInterval(relay: PagerTests.relay, shape: pager.filter.shape, since: Self.second, until: Self.second))
      ])
  }

  @Test func aFinishHintCompletesTheSecondAtOnce() {
    var pager = Self.pager()
    _ = pager.handle(.start)
    let done = pager.handle(.page([], RequestOutcome(ends: [.eose(hints: [.finish])])))
    #expect(done.count == 1)
    #expect(pager.status == .done)
  }

  /// The first answer missed an event the relay had: the second ask brings it, and the second pages as usual.
  @Test func anEventOnTheSecondAskIsPagedAsUsual() {
    var pager = Self.pager()
    _ = pager.handle(.start)
    let note = PagerTests.notes([Self.second])
    let relay = PagedRelay(events: note)
    var commands = pager.handle(.page([], Self.empty))
    var asked = 0
    while case .fetch(let filter)? = commands.first, asked < 10 {
      asked += 1
      let (events, outcome) = relay.answer(filter)
      commands = pager.handle(.page(events, outcome))
    }
    #expect(pager.status == .done)
    #expect(pager.seen == Set(note.map(\.id)))
  }

  @Test func outOfPagesAfterOneEmptyAnswerTheSecondStaysPartial() {
    var pager = Self.pager(maxPages: 1)
    _ = pager.handle(.start)
    #expect(pager.handle(.page([], Self.empty)) == [.stalled(.pageBudget)])
    #expect(pager.oldest == nil)
  }
}
