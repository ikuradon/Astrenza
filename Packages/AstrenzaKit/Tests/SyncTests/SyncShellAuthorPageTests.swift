import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A profile's pages of an author's posts on the sync shell (decision 0002, "Profiles"): which relays they ask, what
/// they store and claim, the sessions they open and close, and how they end.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellAuthorPageTests {
  typealias Fix = SyncFixtures

  static let stranger = TestSigner(label: "shell-stranger")
  static let relayD = RelayURL("wss://relay-d.example.com")

  /// Fetches a page and settles the network until it ended: its requests go out after awaits a settle does not wait
  /// for (the session opens and submits, a follow-up round). `nil` when the test was stopped first.
  private func page(_ bed: SyncTestBed, of author: TestSigner, until: Int64? = nil) async -> AuthorPages.Result? {
    let ended = PageEnd()
    let page = Task {
      let result = await bed.sync.fetchAuthorPage(author.publicKey, until: until)
      await ended.set()
      return result
    }
    guard
      await spin(until: {
        await bed.settle()
        return await ended.value
      })
    else { return nil }
    return await page.value
  }

  @Test func aFollowedAuthorsPageAsksItsWriteRelayAndClaimsHowFarItReached() async throws {
    let notes = Fix.notes(Fix.authors[0], count: 60)
    let bed = try SyncWorld.make(notes: [0: notes])
    await bed.discoverAndStart()
    let result = try #require(await page(bed, of: Fix.authors[0]))
    #expect(result.asked == [Fix.relayA] && result.answered == [Fix.relayA])
    #expect(result.lowerBound == notes[AuthorPages.pageLimit - 1].createdAt)
    #expect(result.failure == nil)
    let stored = try bed.store.events(matching: Filter(authors: [Fix.authors[0].publicKey], kinds: [1]))
    #expect(stored.count >= AuthorPages.pageLimit)

    let next = try #require(await page(bed, of: Fix.authors[0], until: result.lowerBound))
    #expect(next.lowerBound == nil, "the relay sent the last 11 posts, fewer than a page")
    #expect(next.posts == 11)
    #expect(try bed.store.events(matching: Filter(authors: [Fix.authors[0].publicKey], kinds: [1])).count == 60)
  }

  /// A stranger has no route yet: the account's own read relay is asked, its kind 10002 comes back with the page, and
  /// the write relay it names is asked once more on a session of its own that closes when the page ended.
  @Test func aStrangersPageFollowsTheRelayListItBringsOnASessionThatClosesAfter() async throws {
    let stranger = Self.stranger
    let list = stranger.sign(
      createdAt: Fix.now - 4000, kind: 10_002, tags: [["r", Self.relayD.string, "write"]], content: "")
    let early = (0..<3).map { stranger.sign(createdAt: Fix.now - 100 - Int64($0), kind: 1, content: "early \($0)") }
    let later = (0..<4).map { stranger.sign(createdAt: Fix.now - 200 - Int64($0), kind: 1, content: "later \($0)") }
    let bed = try SyncWorld.make()
    bed.network.add(Fix.relay(Fix.own, [list] + early))
    bed.network.add(Fix.relay(Self.relayD, later))
    await bed.discoverAndStart()
    #expect(await bed.sync.sessions[Self.relayD] == nil)
    let result = try #require(await page(bed, of: stranger))
    #expect(result.asked == [Fix.own, Self.relayD])
    #expect(result.answered == [Fix.own, Self.relayD])
    #expect(result.posts == 7)
    let stored = try bed.store.events(matching: Filter(authors: [stranger.publicKey], kinds: [1]))
    #expect(Set(stored.map(\.id)) == Set((early + later).map(\.id)))
    #expect(await bed.sync.sessions[Self.relayD] == nil, "the page's own session stayed open")
    #expect(await bed.sync.sessions[Fix.own] == .own, "the plan's session was closed")
    #expect(await bed.sync.authorSessionUsers.isEmpty)
  }

  @Test func aPageNoRelayAnswersEndsAtItsDeadline() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3, neverAnswer: true)
    await bed.discoverAndStart()
    let page = Task { await bed.sync.fetchAuthorPage(Fix.authors[0].publicKey, until: nil) }
    // The deadline counts from when the page waits on its relays, after its submits.
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    await bed.advance(by: .seconds(9))
    #expect(await bed.sync.authorPages.fetches.count == 1, "the page ended before its deadline")
    await bed.advance(by: .seconds(1))
    // Without the deadline the page would wait for good: fail on that instead of waiting with it.
    guard await spin(until: { await bed.sync.authorPages.fetches.isEmpty }) else {
      Issue.record("the page did not end at its deadline")
      return
    }
    let result = await page.value
    #expect(result.asked == [Fix.relayA, Fix.relayB])
    #expect(result.failure == .noAnswer)
  }

  /// One write relay answers and the other never does: the page ends for display the grace after the answer, not at
  /// the deadline; the other relay's request runs on, holding its session, and is cancelled at its deadline.
  @Test func aPageEndsAGraceAfterItsFirstRelayAnswered() async throws {
    let author = Fix.authors[0]
    let notes = Fix.notes(author, count: 5)
    let discovery =
      Fix.accountEvents(follows: [author]) + [Fix.relayList(author, write: [Fix.relayA, Fix.relayB])]
    let bed = try SyncTestBed(
      account: Fix.account.publicKey, settings: Fix.settings,
      relays: [
        Fix.relay(Fix.bootA, discovery), Fix.relay(Fix.bootB), Fix.relay(Fix.own), Fix.relay(Fix.relayA, notes),
        Fix.relay(Fix.relayB, notes) { $0.neverAnswer = true },
      ])
    await bed.discoverAndStart()
    let ended = PageEnd()
    let page = Task {
      let result = await bed.sync.fetchAuthorPage(author.publicKey, until: nil)
      await ended.set()
      return result
    }
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    #expect(await !ended.value, "the page ended without waiting for relay B")
    await bed.advance(by: .milliseconds(AuthorPages.grace.milliseconds - 1))
    #expect(await !ended.value, "the page ended before its grace")
    await bed.advance(by: .milliseconds(1))
    guard await spin(until: { await ended.value }, "the page did not end at its grace") else { return }
    let result = await page.value
    #expect(result.asked == [Fix.relayA, Fix.relayB])
    #expect(result.answered == [Fix.relayA])
    #expect(result.posts == 5)
    #expect(result.failure == nil)
    let rest = try #require(result.rest, "relay B's request was cancelled at the grace")
    #expect(await bed.sync.authorPages.hasLate(rest))

    await bed.advance(by: .milliseconds(AuthorPages.deadline.milliseconds - AuthorPages.grace.milliseconds - 1))
    #expect(await bed.sync.authorPages.hasLate(rest), "relay B's request was cancelled before its deadline")
    await bed.advance(by: .milliseconds(1))
    let final = await bed.sync.authorPageRest(rest)
    #expect(final?.answered == [Fix.relayA])
    #expect(await bed.sync.authorPages.fetches.isEmpty)
  }

  /// A relay that answers after the grace still brings its posts: they reach the store (the lists take them from
  /// there as late inserts), the page's final result counts them, and its session closes after.
  @Test func aRelayThatAnswersAfterTheGraceStillBringsItsPosts() async throws {
    let stranger = Self.stranger
    let relayE = RelayURL("wss://relay-e.example.com")
    let list = stranger.sign(
      createdAt: Fix.now - 4000, kind: 10_002,
      tags: [["r", Self.relayD.string, "write"], ["r", relayE.string, "write"]],
      content: "")
    let older = (0..<3).map { stranger.sign(createdAt: Fix.now - 1000 - Int64($0), kind: 1, content: "older \($0)") }
    let newer = (0..<4).map { stranger.sign(createdAt: Fix.now - 100 - Int64($0), kind: 1, content: "newer \($0)") }
    let bed = try SyncWorld.make()
    bed.network.add(Fix.relay(Self.relayD, older))
    bed.network.add(Fix.relay(relayE, newer) { $0.neverAnswer = true })
    await bed.discoverAndStart()
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: list))], from: Fix.own)
    let ended = PageEnd()
    let page = Task {
      let result = await bed.sync.fetchAuthorPage(stranger.publicKey, until: nil)
      await ended.set()
      return result
    }
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    await bed.advance(by: AuthorPages.grace)
    guard await spin(until: { await ended.value }, "the page did not end at its grace") else { return }
    let result = await page.value
    #expect(result.answered == [Self.relayD] && result.posts == 3)
    let rest = try #require(result.rest, "relay E's request was cancelled at the grace")
    func stored() throws -> Set<EventID> {
      Set(try bed.store.events(matching: Filter(authors: [stranger.publicKey], kinds: [1])).map(\.id))
    }
    #expect(try stored() == Set(older.map(\.id)))

    await bed.advance(by: .seconds(2))
    await bed.answerHeld(on: relayE)
    #expect(try stored() == Set((older + newer).map(\.id)), "relay E's posts did not reach the store")
    let final = await bed.sync.authorPageRest(rest)
    #expect(final?.answered == [Self.relayD, relayE])
    #expect(final?.posts == 7)
    #expect(await bed.sync.sessions[relayE] == nil, "the late relay's session stayed open")
    #expect(await bed.sync.authorSessionUsers.isEmpty)
  }

  @Test func withoutANetworkPathAPageFailsAtOnce() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 5)])
    await bed.discoverAndStart()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    let ended = PageEnd()
    let page = Task {
      let result = await bed.sync.fetchAuthorPage(Fix.authors[0].publicKey, until: nil)
      await ended.set()
      return result
    }
    // A page that waited on its relays would never end here (the clock does not move): fail instead of waiting.
    guard await spin(until: { await ended.value }, "the page waited without a network path") else { return }
    let result = await page.value
    #expect(result.failure == .noConnection)
    #expect(result.asked.isEmpty)
    #expect(await bed.sync.authorPages.fetches.isEmpty)
  }

  @Test func aPathThatGoesAwayEndsTheRoundsRunning() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3, neverAnswer: true)
    await bed.discoverAndStart()
    let page = Task { await bed.sync.fetchAuthorPage(Fix.authors[0].publicKey, until: nil) }
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    guard await spin(until: { await bed.sync.authorPages.fetches.isEmpty }) else {
      Issue.record("the page waited on its relays without a network path")
      return
    }
    let result = await page.value
    #expect(result.asked == [Fix.relayA, Fix.relayB])
    #expect(result.failure == .noConnection)
  }

  /// A request queued on a socket that never opens ends neither by itself nor by the pool's disconnects: losing the
  /// network path ends the page at once, without the clock moving to its deadline.
  @Test func aPathThatGoesAwayEndsARequestQueuedOnASocketThatNeverOpened() async throws {
    let stranger = Self.stranger
    let list = stranger.sign(
      createdAt: Fix.now - 4000, kind: 10_002, tags: [["r", Self.relayD.string, "write"]], content: "")
    let bed = try SyncWorld.make()
    bed.network.add(Fix.relay(Self.relayD))
    bed.network.setSilent(Self.relayD)
    await bed.discoverAndStart()
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: list))], from: Fix.own)
    let page = Task { await bed.sync.fetchAuthorPage(stranger.publicKey, until: nil) }
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.settle()
    #expect(await bed.sync.authorPages.fetches.count == 1, "the queued request ended by itself")
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    guard
      await spin(
        until: {
          await bed.settle()
          return await bed.sync.authorPages.fetches.isEmpty
        }, "the page waited on a queued request without a network path")
    else { return }
    let result = await page.value
    #expect(result.asked == [Self.relayD])
    #expect(result.failure == .noConnection)
  }

  @Test func aPageEndsWhenTheSyncStops() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3, neverAnswer: true)
    await bed.discoverAndStart()
    let page = Task { await bed.sync.fetchAuthorPage(Fix.authors[0].publicKey, until: nil) }
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    await bed.sync.stop()
    #expect(await page.value.lowerBound == nil)
    #expect(await bed.sync.fetchAuthorPage(Fix.authors[0].publicKey, until: nil).failure == .noRelay)
  }

  @Test func withoutARelayToAskAPageFailsAtOnce() async throws {
    let bed = try SyncWorld.make()
    #expect(await bed.sync.fetchAuthorPage(Self.stranger.publicKey, until: nil).failure == .noRelay)
    #expect(await bed.sync.authorPages.fetches.isEmpty)
  }

  @Test func inMobileDataModeAPageAsksFewerPostsOnFewerRelays() async throws {
    var settings = Fix.settings
    settings.mobileData = true
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 30)], settings: settings)
    await bed.discoverAndStart()
    let page = Task { await bed.sync.fetchAuthorPage(Fix.authors[0].publicKey, until: nil) }
    guard await spin(until: { await !bed.sync.authorWaiters.isEmpty }) else { return }
    let fetch = await bed.sync.authorPages.fetches.values.first
    #expect(fetch?.limit == AuthorPages.mobileDataPageLimit)
    #expect(fetch?.asked == [Fix.relayA])
    guard
      await spin(until: {
        await bed.settle()
        return await bed.sync.authorWaiters.isEmpty
      })
    else { return }
    #expect(await page.value.lowerBound != nil)
  }
}

// MARK: Relays that cap their answers

extension SyncShellAuthorPageTests {
  /// Pages a stranger whose only write relay is relay D (it holds 60 posts) as the profile does: each page starts where
  /// the last one claimed, else where its relays reached (`ProfileBound.cursor`), until a page brings nothing older.
  private func pagesOfAStrangerOnRelayD(
    _ bed: SyncTestBed, _ stranger: TestSigner
  ) async throws -> [AuthorPages.Result]? {
    let list = stranger.sign(
      createdAt: Fix.now - 4000, kind: 10_002, tags: [["r", Self.relayD.string, "write"]], content: "")
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: list))], from: Fix.own)
    var results: [AuthorPages.Result] = []
    var until: Int64?
    repeat {
      guard let result = await page(bed, of: stranger, until: until) else { return nil }
      results.append(result)
      until = result.lowerBound ?? result.reached
    } while until != nil && results.count < 10
    return results
  }

  /// Relay D advertises a `max_limit` of 20: a page asks it 20 posts, and 20 fill the page, so each page claims how
  /// far it reached and the next starts there, down to the last of the 60 posts.
  @Test func aRelaysLowerMaxLimitFillsThePageAndPagingReachesEveryPost() async throws {
    let stranger = TestSigner(label: "shell-capped-stranger")
    let notes = Fix.notes(stranger, count: 60)
    let bed = try SyncWorld.make()
    bed.network.add(Fix.relay(Self.relayD, notes) { $0.maxLimit = 20 })
    bed.fetcher.set(RelayInformationDocument(maxLimit: 20), for: Self.relayD)
    await bed.discoverAndStart()
    // The relay's NIP-11 document is known before the first page: the pool reads it when a session opens.
    #expect(await bed.sync.ensureSession(Self.relayD, role: .discovery))
    await bed.settle()
    let results = try #require(try await pagesOfAStrangerOnRelayD(bed, stranger))
    #expect(results.map(\.lowerBound) == [notes[19], notes[38], notes[57]].map(\.createdAt) + [nil, nil])
    #expect(results.map(\.reached) == [notes[19], notes[38], notes[57], notes[59]].map(\.createdAt) + [nil])
    #expect(results.allSatisfy { $0.failure == nil })
    let stored = try bed.store.events(matching: Filter(authors: [stranger.publicKey], kinds: [1]))
    #expect(Set(stored.map(\.id)) == Set(notes.map(\.id)))
  }

  /// Relay D sends at most 20 posts whatever the limit and does not say so: no page is filled, so none claims a
  /// bound, but each next page starts where the relay reached, and paging reaches every post.
  @Test func aRelayThatCapsItsAnswersSilentlyIsPagedFromWhereItReached() async throws {
    let stranger = TestSigner(label: "shell-silent-stranger")
    let notes = Fix.notes(stranger, count: 60)
    let bed = try SyncWorld.make()
    bed.network.add(Fix.relay(Self.relayD, notes) { $0.silentCap = 20 })
    await bed.discoverAndStart()
    let results = try #require(try await pagesOfAStrangerOnRelayD(bed, stranger))
    #expect(results.allSatisfy { $0.lowerBound == nil }, "a page claimed a bound from fewer posts than it asked")
    #expect(results.map(\.reached) == [notes[19], notes[38], notes[57], notes[59]].map(\.createdAt) + [nil])
    let stored = try bed.store.events(matching: Filter(authors: [stranger.publicKey], kinds: [1]))
    #expect(Set(stored.map(\.id)) == Set(notes.map(\.id)))
  }
}

private actor PageEnd {
  private(set) var value = false
  func set() { value = true }
}
