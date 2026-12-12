import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The pages of one author's posts a profile asks for (decision 0002, "Profiles"): the relays, what each request asks,
/// when a page ends and how far down it lets the profile list show.
struct AuthorPagesTests {
  static let author = TestSigner(label: "author-pages-author")
  static let other = TestSigner(label: "author-pages-other")
  static let relayA = RelayURL("wss://relay-a.example.com")
  static let relayB = RelayURL("wss://relay-b.example.com")
  static let relayC = RelayURL("wss://relay-c.example.com")
  static let relayD = RelayURL("wss://relay-d.example.com")
  static let own = RelayURL("wss://own.example.com")
  static let index = BootstrapRelays.indexes[0]

  static func relayList(_ signer: TestSigner, write: [RelayURL], at time: Int64 = 1_000) -> Event {
    signer.sign(createdAt: time, kind: 10_002, tags: write.map { ["r", $0.string, "write"] }, content: "")
  }

  static func notes(_ count: Int, newest: Int64, step: Int64 = 10, kind: Int = 1) -> [Event] {
    (0..<count).map { author.sign(createdAt: newest - Int64($0) * step, kind: kind, content: "note \($0)") }
  }

  // MARK: Relays

  @Test func theAuthorsRelayListWinsAndIndexRelaysAreNeverAsked() {
    let relays = AuthorPages.relays(
      for: Self.author.publicKey,
      lists: [
        Self.relayList(Self.author, write: [Self.index, Self.relayA, Self.relayB]),
        Self.relayList(Self.other, write: [Self.relayD]),
      ], fallbacks: [[Self.relayC], [Self.own]], open: [], limit: 3)
    #expect(relays == [Self.relayA, Self.relayB])
  }

  @Test func theNewestRelayListCountsAndAKindThreeMapIsTheNextStep() {
    let older = Self.relayList(Self.author, write: [Self.relayD], at: 500)
    let newer = Self.relayList(Self.author, write: [Self.relayA], at: 900)
    #expect(AuthorPages.writeRelays(of: Self.author.publicKey, lists: [older, newer]) == [Self.relayA])
    let map = Self.author.sign(
      createdAt: 800, kind: 3, tags: [], content: #"{"\#(Self.relayB.string)":{"read":false,"write":true}}"#)
    #expect(AuthorPages.writeRelays(of: Self.author.publicKey, lists: [map]) == [Self.relayB])
  }

  @Test func withoutListsThePlanThenTheOwnReadRelaysAreAsked() {
    var plan = OutboxPlan()
    plan.relaysByAuthor[Self.author.publicKey] = [Self.index, Self.relayC]
    #expect(
      AuthorPages.relays(
        for: Self.author.publicKey, lists: [],
        fallbacks: [plan.relaysByAuthor[Self.author.publicKey] ?? [], [Self.own]], open: [],
        limit: 3)
        == [Self.relayC])
    #expect(
      AuthorPages.relays(
        for: Self.author.publicKey, lists: [], fallbacks: [[], [Self.index, Self.own]], open: [], limit: 3) == [
          Self.own
        ])
    #expect(
      AuthorPages.relays(for: Self.author.publicKey, lists: [], fallbacks: [[], []], open: [], limit: 3)
        .isEmpty)
  }

  @Test func openRelaysComeFirstAndTheLimitHolds() {
    let list = Self.relayList(Self.author, write: [Self.relayA, Self.relayB, Self.relayC, Self.relayD])
    let relays = AuthorPages.relays(
      for: Self.author.publicKey, lists: [list], fallbacks: [], open: [Self.relayC, Self.relayD],
      limit: 2)
    #expect(relays == [Self.relayC, Self.relayD])
  }

  // MARK: Requests

  @Test func theNewestPageAlsoAsksForTheLists() throws {
    var pages = AuthorPages()
    let (_, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 50, relays: [Self.relayA, Self.relayB])
    #expect(requests.map(\.relay) == [Self.relayA, Self.relayB])
    #expect(requests.allSatisfy { AuthorPages.isAuthorPage($0.spec.id) && $0.spec.mode == .fetch })
    let filters = try #require(requests.first?.spec.filters)
    #expect(filters.count == 2)
    #expect(filters[0].authors == [Self.author.publicKey] && filters[0].kinds == [1, 5, 6])
    #expect(filters[0].limit == 50 && filters[0].until == nil)
    #expect(filters[1].kinds == [0, 3, 10_002] && filters[1].limit == 3)
  }

  @Test func anOlderPageAsksOnlyForPostsUntilItsBound() throws {
    var pages = AuthorPages()
    let (_, requests) = pages.start(author: Self.author.publicKey, until: 5_000, limit: 20, relays: [Self.relayA])
    let filters = try #require(requests.first?.spec.filters)
    #expect(filters.count == 1)
    #expect(filters[0].until == 5_000 && filters[0].limit == 20)
  }

  @Test func aPageWithoutRelaysFailsAtOnce() {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(author: Self.author.publicKey, until: nil, limit: 50, relays: [])
    #expect(requests.isEmpty)
    #expect(!pages.isRunning(fetch))
    let ended = pages.end(fetch)
    #expect(ended == nil)
    #expect(AuthorPages.Result().failure == .noRelay)
  }

  // MARK: End and bound

  @Test func aRoundEndsWhenEveryRequestEndedAndThePageClaimsTheNewestOldestOfFullPages() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB, Self.relayC])
    // Relay A fills the page down to 980, relay B fills it down to 940, relay C sends fewer.
    pages.received(requests[0].spec.id, Self.notes(3, newest: 1_000))
    pages.received(requests[1].spec.id, Self.notes(3, newest: 960))
    pages.received(requests[2].spec.id, Self.notes(1, newest: 500))
    // Another author's events and the lists do not count.
    pages.received(requests[2].spec.id, [Self.other.sign(createdAt: 100, kind: 1, content: "x")])
    do {
      let value = pages.finished(requests[0].spec.id, answered: true)
      #expect(value == nil)
    }
    do {
      let value = pages.finished(requests[1].spec.id, answered: true)
      #expect(value == nil)
    }
    #expect(pages.isRunning(fetch))
    do {
      let value = pages.finished(requests[2].spec.id, answered: false)
      #expect(value == fetch)
    }
    #expect(!pages.isRunning(fetch))
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.lowerBound == 980, "relay A filled the page only down to 980")
    #expect(result.asked == [Self.relayA, Self.relayB, Self.relayC])
    #expect(result.answered == [Self.relayA, Self.relayB])
    #expect(result.posts == 7)
    #expect(result.failure == nil)
  }

  @Test func deletionsFillAPageButAreNoPosts() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA])
    pages.received(requests[0].spec.id, Self.notes(2, newest: 1_000) + Self.notes(1, newest: 900, kind: 5))
    _ = pages.finished(requests[0].spec.id, answered: true)
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.lowerBound == 900)
    #expect(result.posts == 2)
  }

  @Test func noFullPageClaimsNoBound() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA])
    pages.received(requests[0].spec.id, Self.notes(2, newest: 1_000))
    _ = pages.finished(requests[0].spec.id, answered: true)
    let ended = pages.end(fetch)
    #expect(try #require(ended).lowerBound == nil)
  }

  @Test func aPageNoRelayAnsweredFailsWithNoAnswer() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA])
    _ = pages.finished(requests[0].spec.id, answered: false)
    let ended = pages.end(fetch)
    #expect(try #require(ended).failure == .noAnswer)
  }

  @Test func theDeadlineCancelsTheRequestsStillRunning() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB])
    _ = pages.finished(requests[0].spec.id, answered: true)
    let expired = pages.expire(fetch, at: .seconds(0))
    #expect(expired.map(\.relay) == [Self.relayB])
    #expect(expired.map(\.id) == [requests[1].spec.id])
    #expect(!pages.isRunning(fetch))
    // A late end of a cancelled request changes nothing.
    do {
      let value = pages.finished(requests[1].spec.id, answered: true)
      #expect(value == nil)
    }
    let ended = pages.end(fetch)
    #expect(try #require(ended).answered == [Self.relayA])
  }

  @Test func aRoundEndsAGraceAfterItsFirstAnswerAndNeverPastItsDeadline() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB, Self.relayC])
    let since = Instant.seconds(100)
    let end = pages.waits(fetch, from: since)
    #expect(end == since + AuthorPages.deadline, "no relay answered yet")
    // A request that ended without an answer starts no grace.
    _ = pages.finished(requests[0].spec.id, answered: false)
    do {
      let answer = pages.answered(requests[0].spec.id, at: .seconds(101))
      #expect(answer == nil)
    }
    _ = pages.finished(requests[1].spec.id, answered: true)
    let answer = pages.answered(requests[1].spec.id, at: .seconds(102))
    let first = try #require(answer)
    #expect(first.fetch == fetch)
    #expect(first.end == Instant.seconds(102) + AuthorPages.grace)
    #expect(pages.isRunning(fetch), "relay C still runs until the grace ends")

    // An answer late in the round moves its end no later than the deadline.
    var late = AuthorPages()
    let (lateFetch, lateRequests) = late.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB])
    _ = late.waits(lateFetch, from: since)
    _ = late.finished(lateRequests[0].spec.id, answered: true)
    let lateAnswer = late.answered(lateRequests[0].spec.id, at: since + .seconds(9))
    let lateEnd = try #require(lateAnswer)
    #expect(lateEnd.end == since + AuthorPages.deadline)
  }

  @Test func anAnswerBeforeTheRoundWaitsCountsItsGraceFromTheWait() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB])
    _ = pages.finished(requests[0].spec.id, answered: true)
    do {
      let answer = pages.answered(requests[0].spec.id, at: .seconds(1))
      #expect(answer == nil, "the round does not wait yet")
      let end = pages.waits(fetch, from: .seconds(5))
      #expect(end == Instant.seconds(5) + AuthorPages.grace)
    }
    // A follow-up round waits for its own first answer.
    _ = pages.expire(fetch, at: Instant.seconds(5) + AuthorPages.grace)
    let second = pages.followUp(fetch, relays: [Self.relayC])
    #expect(second.count == 1)
    let secondEnd = pages.waits(fetch, from: .seconds(20))
    #expect(secondEnd == Instant.seconds(20) + AuthorPages.deadline)
  }

  @Test func aPageWithoutANetworkPathFailsWithNoConnectionUnlessARelayAnswered() {
    #expect(AuthorPages.Result(offline: true).failure == .noConnection)
    #expect(AuthorPages.Result(asked: [Self.relayA], offline: true).failure == .noConnection)
    #expect(AuthorPages.Result(asked: [Self.relayA], answered: [Self.relayA], offline: true).failure == nil)
  }

  @Test func aFollowUpRoundAsksOnlyRelaysNotAskedYet() throws {
    var pages = AuthorPages()
    let (fetch, first) = pages.start(author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA])
    #expect(pages.followUp(fetch, relays: [Self.relayB]).isEmpty, "a round still runs")
    _ = pages.finished(first[0].spec.id, answered: true)
    let second = pages.followUp(fetch, relays: [Self.relayA, Self.index, Self.relayB])
    #expect(second.map(\.relay) == [Self.relayB])
    #expect(pages.fetches[fetch]?.rounds == 2)
    pages.received(second[0].spec.id, Self.notes(3, newest: 700))
    do {
      let value = pages.finished(second[0].spec.id, answered: true)
      #expect(value == fetch)
    }
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.asked == [Self.relayA, Self.relayB])
    #expect(result.lowerBound == 680)
  }

  @Test func aRelayThatRepeatsOneEventFillsNoPage() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB])
    // Relay A answers honestly down to 700; relay B sends the newest post `limit` times.
    pages.received(requests[0].spec.id, Self.notes(3, newest: 720))
    let repeated = Self.notes(1, newest: 1_000)[0]
    pages.received(requests[1].spec.id, [repeated, repeated])
    pages.received(requests[1].spec.id, [repeated])
    _ = pages.finished(requests[0].spec.id, answered: true)
    _ = pages.finished(requests[1].spec.id, answered: true)
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.lowerBound == 700, "only relay A filled the page")
    #expect(result.posts == 4, "relay B sent one post, however often")
  }

  @Test func postsNewerThanTheBoundOfAnOlderPageAreNotCounted() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(author: Self.author.publicKey, until: 900, limit: 2, relays: [Self.relayA])
    pages.received(requests[0].spec.id, Self.notes(1, newest: 2_000) + Self.notes(1, newest: 800))
    _ = pages.finished(requests[0].spec.id, answered: true)
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.posts == 1)
    #expect(result.lowerBound == nil)
  }
}

// MARK: Requests the grace cut short

extension AuthorPagesTests {
  /// The grace ends the round and the page for display; the relay it cut short runs on, and the page's final result
  /// counts what it brought: its claim may lie above the display's, never below what a relay that filled proved.
  @Test func aRequestTheGraceCutShortRunsOnAndCountsInTheFinalResult() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB])
    let (onA, onB) = (requests[0].spec.id, requests[1].spec.id)
    _ = pages.waits(fetch, from: .seconds(100))
    pages.received(onA, Self.notes(3, newest: 500))
    _ = pages.finished(onA, answered: true)
    let answer = pages.answered(onA, at: .seconds(101))
    let grace = try #require(answer).end
    let cancelled = pages.expire(fetch, at: grace)
    #expect(cancelled.isEmpty, "relay B was cancelled at the grace")
    #expect(!pages.isRunning(fetch) && pages.hasLate(fetch))
    #expect(pages.lateDeadline(fetch) == Instant.seconds(100) + AuthorPages.deadline)

    let ended = pages.end(fetch)
    let shown = try #require(ended)
    #expect(shown.lowerBound == 480 && shown.answered == [Self.relayA] && shown.rest == fetch)
    let early = pages.endRest(fetch)
    #expect(early == nil, "the page ended while relay B runs")

    pages.received(onB, Self.notes(3, newest: 900))
    let round = pages.finished(onB, answered: true)
    #expect(round == nil, "a late request ended a round")
    let rest = pages.endRest(fetch)
    let final = try #require(rest)
    #expect(final.lowerBound == 880)
    #expect(final.answered == [Self.relayA, Self.relayB])
    #expect(final.posts == 6 && final.rest == nil)
    #expect(pages.fetches.isEmpty)
  }

  /// A late request still running at its deadline is cancelled; what it brought counts only when it filled the page.
  @Test func aLateRequestIsCancelledAtItsDeadline() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 3, relays: [Self.relayA, Self.relayB])
    let (onA, onB) = (requests[0].spec.id, requests[1].spec.id)
    _ = pages.waits(fetch, from: .seconds(100))
    pages.received(onA, Self.notes(3, newest: 500))
    _ = pages.finished(onA, answered: true)
    _ = pages.expire(fetch, at: .seconds(104))
    _ = pages.end(fetch)
    pages.received(onB, Self.notes(2, newest: 900))
    let deadline = Instant.seconds(100) + AuthorPages.deadline
    let early = pages.expireLate(fetch, at: deadline - .milliseconds(1))
    #expect(early.isEmpty)
    let due = pages.expireLate(fetch, at: deadline)
    #expect(due.map(\.id) == [onB])
    let round = pages.finished(onB, answered: false)
    #expect(round == nil)
    let rest = pages.endRest(fetch)
    let final = try #require(rest)
    #expect(final.lowerBound == 480, "two posts of a cut request held the claim")
    #expect(final.answered == [Self.relayA] && final.posts == 5)
  }
}

// MARK: Relays that send fewer than the page's limit

extension AuthorPagesTests {
  /// A relay whose session plans with a `max_limit` below the page's limit is asked that many (the pool would lower the
  /// limit so), and a full answer of that many fills the page; another relay is asked the page's limit.
  @Test func aRelaysLowerMaxLimitIsAskedAndAFullAnswerOfItFillsThePage() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: nil, limit: 5, relays: [Self.relayA, Self.relayB],
      maxLimits: [Self.relayA: 2, Self.relayB: 10])
    #expect(requests.map { $0.spec.filters[0].limit } == [2, 5])
    pages.received(requests[0].spec.id, Self.notes(2, newest: 1_000))
    pages.received(requests[1].spec.id, Self.notes(3, newest: 1_000))
    _ = pages.finished(requests[0].spec.id, answered: true)
    _ = pages.finished(requests[1].spec.id, answered: true)
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.lowerBound == 990, "relay A sent the two it was asked for")
    #expect(result.reached == 990)
  }

  /// No relay filled the page: it claims nothing, and how far its relays reached is the newest of the oldest post each
  /// sent older than the page's `until` (a relay may cap its answers without saying so). One that sent nothing older
  /// does not count.
  @Test func aPageNoRelayFilledReachesTheNewestOldestPostOlderThanItsUntil() throws {
    var pages = AuthorPages()
    let (fetch, requests) = pages.start(
      author: Self.author.publicKey, until: 900, limit: 5, relays: [Self.relayA, Self.relayB, Self.relayC])
    pages.received(requests[0].spec.id, Self.notes(3, newest: 900, step: 100))
    pages.received(requests[1].spec.id, Self.notes(2, newest: 880))
    pages.received(requests[2].spec.id, Self.notes(1, newest: 900))
    for request in requests { _ = pages.finished(request.spec.id, answered: true) }
    let ended = pages.end(fetch)
    let result = try #require(ended)
    #expect(result.lowerBound == nil)
    #expect(result.reached == 870, "relay B reached 870, relay A 700; relay C sent only the post at the page's until")
  }
}
