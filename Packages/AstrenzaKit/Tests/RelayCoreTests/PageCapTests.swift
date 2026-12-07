import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

/// How a page cap is proven, disproven and remembered (decision 0002, "Completeness").
struct PageCapTests {
  static let relay = PagerTests.relay

  /// Runs a pager like `PagerTests.run`, letting `change` alter the relay before each fetch (by fetch number).
  static func run(
    _ relay: PagedRelay, limit: Int, knownCap: Int? = nil, change: (Int, inout PagedRelay) -> Void = { _, _ in }
  ) -> PagerMachine {
    var relay = relay
    var pager = PagerMachine(
      relay: Self.relay, filter: PagerTests.base, until: 2000, pageLimit: limit, knownCap: knownCap, maxPages: 50)
    var pending = pager.handle(.start)
    var fetches = 0
    while let command = pending.first {
      pending.removeFirst()
      guard case .fetch(let page) = command else { continue }
      fetches += 1
      change(fetches, &relay)
      let (events, outcome) = relay.answer(page)
      pending += pager.handle(.page(events, outcome))
    }
    return pager
  }

  @Test func aPageLargerThanTheSeededCapDisprovesIt() {
    // An honest relay with ten events in ten seconds and a wrong seeded cap of one.
    let events = PagerTests.notes(Array(stride(from: 1900, through: 1000, by: -100)))
    let pager = Self.run(PagedRelay(events: events), limit: 10, knownCap: 1)
    #expect(pager.status == .done)
    #expect(pager.provenCap == nil)
    #expect(pager.capEstimate == 10)
    #expect(pager.largestPage == 10)
  }

  @Test func aLateOlderEventDoesNotStopLaterCompletions() {
    // The boundary page holds the oldest second; an older event arrives before the confirmation, which looks like a
    // cut boundary page. That pager may stall, but its single proof must not seed the next pager.
    let events = PagerTests.notes([1500, 1400, 1300])
    let late = PagerTests.author.sign(createdAt: 1200, kind: 1, content: "synthetic late")
    let first = Self.run(PagedRelay(events: events), limit: 10) { fetch, relay in
      if fetch == 3 { relay.events.append(late) }
    }
    #expect(first.provenCap == 1)
    var caps = ObservedPageCaps()
    caps.record(1, relay: Self.relay, at: .seconds(10))
    #expect(caps.cap(relay: Self.relay, now: .seconds(20)) == nil)
    let later = Self.run(
      PagedRelay(events: events + [late]), limit: 10, knownCap: caps.cap(relay: Self.relay, now: .seconds(20)))
    #expect(later.status == .done)
    // The later pager's answers are larger than the wrong cap, which drops it even if it had been proven twice.
    caps.record(1, relay: Self.relay, at: .seconds(30))
    #expect(caps.cap(relay: Self.relay, now: .seconds(40)) == 1)
    caps.disprove(relay: Self.relay, returned: later.largestPage)
    #expect(caps.cap(relay: Self.relay, now: .seconds(40)) == nil)
  }

  @Test func aCapSeedsOnlyOnceProvenTwiceAndExpires() {
    var caps = ObservedPageCaps()
    caps.record(3, relay: Self.relay, at: .zero)
    #expect(caps.cap(relay: Self.relay, now: .seconds(5)) == nil)
    caps.record(3, relay: Self.relay, at: .seconds(10))
    #expect(caps.cap(relay: Self.relay, now: .seconds(20)) == 3)
    #expect(caps.cap(relay: RelayURL("wss://other.example"), now: .seconds(20)) == nil)
    #expect(caps.cap(relay: Self.relay, now: .seconds(10) + LearnedLimits.lifetime) == nil)
    // A different cap starts over.
    caps.record(2, relay: Self.relay, at: .seconds(30))
    #expect(caps.cap(relay: Self.relay, now: .seconds(40)) == nil)
    // A page no larger than the cap does not disprove it.
    caps.record(2, relay: Self.relay, at: .seconds(50))
    caps.disprove(relay: Self.relay, returned: 2)
    #expect(caps.cap(relay: Self.relay, now: .seconds(60)) == 2)
    // An expired proof does not count towards a second one.
    var stale = ObservedPageCaps()
    stale.record(3, relay: Self.relay, at: .zero)
    stale.record(3, relay: Self.relay, at: .zero + LearnedLimits.lifetime)
    #expect(stale.cap(relay: Self.relay, now: .zero + LearnedLimits.lifetime + .seconds(1)) == nil)
  }
}
