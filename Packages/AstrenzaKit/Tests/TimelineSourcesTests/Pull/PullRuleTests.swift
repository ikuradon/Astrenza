import HomeTimeline
import NostrKit
import RelayCore
import SyncCore
import Synchronization
import Testing

@testable import TimelineSources

/// A clock the test moves by hand.
final class HandClock: Sendable {
  private struct Waits {
    var now = Duration.zero
    var last = 0
    var running: [Int: (until: Duration, end: CheckedContinuation<Void, Never>)] = [:]
  }
  private let waits = Mutex(Waits())

  /// The moment a pull goes on at least (`PullRule.Times.least`) is over at once for the tests that wait for others.
  var host: PullHost { PullHost(wait: { if $0 != PullRule.Times.least { await self.wait($0) } }) }
  /// Each wait lasts until the test ends it.
  var patientHost: PullHost { PullHost(wait: { await self.wait($0) }) }

  private func wait(_ length: Duration) async {
    let number = waits.withLock {
      $0.last += 1
      return $0.last
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { end in
        waits.withLock { $0.running[number] = ($0.now + length, end) }
        if Task.isCancelled { self.end { $0 == number } }
      }
    } onCancel: {
      end { $0 == number }
    }
  }

  private func end(_ picks: (Int) -> Bool) {
    let ended = waits.withLock { waits in
      waits.running.keys.filter(picks).compactMap { waits.running.removeValue(forKey: $0)?.end }
    }
    for end in ended { end.resume() }
  }

  /// Once somebody waits for just that long from now, that time passes.
  func pass(_ length: Duration) async {
    while waits.withLock({ waits in !waits.running.values.contains { $0.until == waits.now + length } }) {
      guard !Task.isCancelled else { return }
      await Task.yield()
    }
    let due = waits.withLock { waits in
      waits.now += length
      return Set(waits.running.filter { $0.value.until <= waits.now }.keys)
    }
    end { due.contains($0) }
  }
}

/// The rule of a pull (docs/spec.md, "A pull"): when it ends, and what the list says then.
@MainActor @Suite(.hangCap)
struct PullRuleTests {
  typealias Fix = HomeFixtures
  let clock = HandClock()
  let old = Fix.event(Fix.key(1), 100)

  @Test func aPullEndsWhenAllAnswered() async {
    let round = PullRound(clock.host)
    round.hear(.answered)
    round.hear(.answered)
    #expect(round.answer == nil)
    round.hear(.ended)
    #expect(await round.over() == .answered)
  }

  /// Relays that answer at once: the planet has turned before it leaves.
  @Test func aPullThatIsAnsweredAtOnceGoesOnForAMoment() async {
    let round = PullRound(clock.patientHost)
    round.hear(.answered)
    round.hear(.ended)
    #expect(round.answer == nil)
    await clock.pass(PullRule.Times.least)
    #expect(await round.over() == .answered)
  }

  @Test func aPullWaitsThreeSecondsForTheOthersOnceOneAnswered() async {
    let round = PullRound(clock.host)
    round.hear(.answered)
    await clock.pass(.seconds(3))
    #expect(await round.over() == .answered)
  }

  @Test func aPullEndsAfterTenSecondsWithoutAnAnswer() async {
    let round = PullRound(clock.host)
    await clock.pass(.seconds(10))
    #expect(await round.over() == .silent)
  }

  @Test func aPullWithoutANetworkEndsAtOnce() {
    let round = PullRound(PullHost(isOffline: { true }))
    #expect(round.answer == .offline)
  }

  /// Nobody pulled: a relay that sends page after page is waited for, and the others only once it is through.
  @Test func aQuestionWithoutAPullWaitsForItsFirstRelay() {
    var rule = PullRule(isPull: false)
    #expect(rule.handle(.began, isOffline: false) == nil)
    #expect(rule.handle(.page, isOffline: false) == nil)
    #expect(rule.handle(.answered, isOffline: false) == .seconds(3))
    _ = rule.handle(.timeIsUp, isOffline: false)
    #expect(rule.answer == .answered)
  }

  /// The planet's orbit shows it. What is not known is not said: until a relay answered, and once the pull is over.
  @Test func aPullTellsWhichRelaysAnsweredUntilItIsOver() async {
    let pulls = ListPulls(clock.host)
    let relays = (1...3).map { RelayURL("wss://\($0).relay.example.com") }
    let round = pulls.begin()
    round.tell(RelayAnswers(asked: Set(relays)))
    #expect(pulls.relays.answers == nil)
    round.hear(RelayAnswers(asked: Set(relays), answered: [relays[0]]))
    round.hear(RelayAnswers(asked: Set(relays), answered: [relays[2]]))
    #expect(pulls.relays.answers == RelayAnswers(asked: Set(relays), answered: [relays[0], relays[2]]))
    round.hear(.ended)
    pulls.end(await round.over(), hasNew: true)
    #expect(pulls.relays.answers == nil)
  }

  // MARK: What the list says

  private func list(_ action: @escaping @MainActor (PullRound) async -> Void) -> HomeTimelineSource {
    var host = HomeSourceHost.manual()
    host.pulls = clock.host
    let source = HomeTimelineSource(authors: [Fix.key(1)], host: host)
    source.start([old], cut: false)
    source.tick(now: 0)
    source.refreshAction = action
    return source
  }

  /// A relay says nothing: the pull ends all the same, says so for a moment, and what that relay sends later goes in
  /// above, unread.
  @Test func aPullThatBroughtNothingSaysSoAndLosesNoLatePost() async {
    let source = list { round in
      round.hear(.answered)
      await round.over()
    }
    source.refresh()
    await clock.pass(.seconds(3))
    while source.isRefreshing { await Task.yield() }
    source.tick(now: 1)
    #expect(source.pulls?.said == .nothingNew)
    await clock.pass(.milliseconds(1_500))
    while source.pulls?.said != nil, !Task.isCancelled { await Task.yield() }
    let late = Fix.event(Fix.key(1), 200)
    source.receive([late])
    source.tick(now: 2)
    #expect(source.rowIDs.first == HomeTimelineSource.rowID(late.id))
    #expect(source.unreadCount == 1)
    #expect(source.pulls?.said == nil)
  }

  /// The new posts say it themselves; those the end of the list loaded meanwhile are not new.
  @Test(arguments: [true, false]) func onlyNewPostsAboveAreNews(_ isNewer: Bool) async {
    var source: HomeTimelineSource?
    let made = list { round in
      source?.receive([Fix.event(Fix.key(1), isNewer ? 200 : 50)])
      round.hear(.answered)
    }
    source = made
    made.refresh()
    while made.isRefreshing { await Task.yield() }
    #expect(made.pulls?.said == nil, "it said something before what came showed")
    made.tick(now: 1)
    #expect(made.rowIDs.count == 2)
    #expect(made.pulls?.said == (isNewer ? nil : .nothingNew))
  }

  @Test func aPullNobodyAnsweredSaysSo() async {
    let source = list { _ in }
    source.refresh()
    while source.isRefreshing { await Task.yield() }
    source.tick(now: 1)
    #expect(source.pulls?.said == .noAnswer)
  }
}
