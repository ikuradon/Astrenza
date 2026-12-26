import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A timeline that is not a part of Home, as the sync machine and the discovery read it (docs/spec.md, "Timelines").
struct TimelineSubjectTests {
  typealias Fix = SyncFixtures

  /// The hashtag's machine, answered by hand.
  struct HashtagRun {
    var mask = FilterMask(Filter(kinds: [1], tagValues: ["t": ["nostr"]]))
    var machine = SyncMachine(config: Fix.config)
    var pages: [(relay: RelayURL, spec: RequestSpec)] = []
    var claims: [CoverageInterval] = []

    init(_ relays: [RelayURL]) {
      let routes = mask.routes(relays)
      for relay in relays { send(.relayStatus(relay, SyncDriver.status(.open))) }
      send(
        .start(
          SyncSetup(
            account: Fix.account, follows: routes.map(\.author),
            routes: Dictionary(uniqueKeysWithValues: routes.map { ($0.author, $0) }),
            coverage: CoverageSnapshot(kinds: mask.kinds))))
    }

    mutating func send(_ input: SyncInput) {
      for command in machine.handle(mask.masked(input), now: .zero, unixTime: Fix.now).map(mask.unmasked) {
        switch command {
        case .submit(let relay, let spec) where spec.mode == .fetch: pages.append((relay, spec))
        case .recordCompleted(let interval):
          claims.append(interval)
          send(.coverageRecorded(interval))
        case .withdrawCoverage(let interval): claims.removeAll { $0.contains(interval.since) }
        default: continue
        }
      }
    }

    mutating func answer(_ events: [Event], unstored: [EventID] = [], end: ChunkEnd = .eose(hints: nil)) {
      guard !pages.isEmpty else { return }
      let (relay, spec) = pages.removeFirst()
      send(.events(relay, spec.id, events, unstored: unstored))
      send(.finished(relay, spec.id, RequestOutcome(ends: spec.filters.map { _ in end })))
    }
  }

  /// Why a relay cannot serve the account: the relay's words are shown as it wrote them, the app's own as a reason that
  /// each language has words for.
  @Test(arguments: [
    (AuthMachine.refusedByRelay + "restricted: members only", LeftOutReason.refused("restricted: members only")),
    (AuthMachine.declined, .authNotAllowed),
  ])
  func aRelayThatCannotServeSaysWhy(words: String, reason: LeftOutReason) {
    var run = HashtagRun([Fix.relayA, Fix.relayB])
    run.send(.routeCannotServe(Fix.relayB, reason: words))
    #expect(run.mask.leftOut(of: [Fix.relayA, Fix.relayB], by: run.machine) == [Fix.relayB: reason])
  }

  /// Relays and the store see the hashtag alone, and a post the store did not take is claimed under neither name.
  @Test func aHashtagIsAskedForAndClaimedAsItself() throws {
    let posts = (0..<2).map {
      Fix.authors[$0].sign(createdAt: Fix.now - 100 * Int64($0 + 1), kind: 1, tags: [["t", "nostr"]], content: "")
    }
    var run = HashtagRun([Fix.relayA])
    let asked = try #require(run.pages.first).spec.filters
    #expect(asked.allSatisfy { $0.authors == nil && $0.kinds == [1] && $0.tagValues == ["t": ["nostr"]] })
    run.answer(posts, unstored: [posts[1].id])
    while !run.pages.isEmpty { run.answer([]) }
    let shape = Filter(kinds: [1], tagValues: ["t": ["nostr"]]).shape
    #expect(!run.claims.isEmpty && run.claims.allSatisfy { $0.shape == shape })
    #expect(run.claims.contains { $0.contains(posts[0].createdAt) })
    #expect(!run.claims.contains { $0.contains(posts[1].createdAt) }, "\(run.claims)")
  }

  /// One relay with nothing to say for a stretch proves nothing about what another one has.
  @Test func aHashtagIsReadOnceEveryRelaySentIt() {
    var run = HashtagRun([Fix.relayA, Fix.relayB])
    while let page = run.pages.first {
      run.answer([], end: page.relay == Fix.relayA ? .eose(hints: nil) : .timedOut)
    }
    #expect(run.claims.allSatisfy { $0.relay == Fix.relayA } && !run.claims.isEmpty)
    #expect(!run.machine.gaps(in: (Fix.now - 3600)...Fix.now).rows.isEmpty)
  }

  /// The new follows are at a list's end.
  @Test func theLastThousandOfALongFollowListAreRead() throws {
    let person = TestSigner(label: "subject-person")
    let people = try (1...1003).map { number in
      try #require(PublicKey(bytes: (0..<32).map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }))
    }
    let list = person.sign(createdAt: 100, kind: 3, tags: people.map { ["p", $0.hex] }, content: "")
    var machine = DiscoveryMachine(account: person.publicKey, followLimit: TimelineSubject.followLimit)
    var queue = machine.handle(.start, now: .zero)
    var result: DiscoveryResult?
    while result == nil, !queue.isEmpty {
      switch queue.removeFirst() {
      case .submit(_, let spec):
        queue += machine.handle(.events(spec.id, spec.filters.contains { $0.matches(list) } ? [list] : []), now: .zero)
        queue += machine.handle(.finished(spec.id), now: .zero)
      case .lookupNIP05(let authors):
        for author in authors { queue += machine.handle(.nip05(author, relays: nil), now: .zero) }
      case .finished(let found): result = found
      default: continue
      }
    }
    #expect(result?.follows == people.suffix(1000))
  }
}

extension CoverageInterval {
  fileprivate func contains(_ second: Int64) -> Bool { since <= second && second <= until }
}
