import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// A range of one second (decision 0002, "Completeness"): there is no older second to confirm an empty answer, so the
/// second is asked again, and only two empty answers, or a `finish` hint, complete it, whether an event came before the
/// first empty answer or not.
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

  static let more = RequestOutcome(ends: [.eose(hints: [.more])])

  /// The relay holds two notes in the second and returns one with a `more` hint, then nothing for the same second asked
  /// again: one empty answer after an event proves nothing either, and with two pages the second stays partial.
  @Test func anEmptyAnswerAfterAnEventCompletesNothingWithoutAPageLeft() {
    var pager = Self.pager(maxPages: 2)
    let notes = PagerTests.notes([Self.second, Self.second])
    _ = pager.handle(.start)
    let again = pager.handle(.page([notes[0]], Self.more))
    guard case .fetch(let filter)? = again.first else {
      Issue.record("the second was not asked again after its first event: \(again)")
      return
    }
    #expect(filter.until == Self.second)
    #expect(pager.handle(.page([], Self.empty)) == [.stalled(.pageBudget)])
    #expect(pager.status == .stalled(.pageBudget))
  }

  /// The same, with pages left: the empty answer is asked once more, and the relay, answering in full again, brings the
  /// missing note; the second completes only after both notes were seen.
  @Test func anEmptyAnswerAfterAnEventIsAskedAgainAndBringsTheMissingEvent() {
    var pager = Self.pager()
    let notes = PagerTests.notes([Self.second, Self.second])
    _ = pager.handle(.start)
    _ = pager.handle(.page([notes[0]], Self.more))
    var commands = pager.handle(.page([], Self.empty))
    guard case .fetch(let filter)? = commands.first else {
      Issue.record("one empty answer after an event ended the second: \(commands)")
      return
    }
    #expect(filter.since == Self.second && filter.until == Self.second)
    let relay = PagedRelay(events: notes)
    var asked = 0
    while case .fetch(let filter)? = commands.first, asked < 10 {
      asked += 1
      let (events, outcome) = relay.answer(filter)
      commands = pager.handle(.page(events, outcome))
    }
    #expect(pager.status == .done)
    #expect(pager.seen == Set(notes.map(\.id)))
  }

  @Test func outOfPagesAfterOneEmptyAnswerTheSecondStaysPartial() {
    var pager = Self.pager(maxPages: 1)
    _ = pager.handle(.start)
    #expect(pager.handle(.page([], Self.empty)) == [.stalled(.pageBudget)])
    #expect(pager.oldest == nil)
  }
}
