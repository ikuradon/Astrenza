import Foundation
import NostrKit
import RelayPool
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// Pull-to-refresh on the sync shell (decision 0002, M2b-6b part 2): `refresh()` resumes and returns once that resume
/// has ended, so the planet of the pull turns while it runs; `state.resuming` shows it.
@Suite(.serialized, .hangCap)
struct SyncShellRefreshTests {
  typealias Fix = SyncFixtures

  @Test func refreshReturnsOnceTheResumeHasEnded() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 2)])
    await bed.discoverAndStart()
    #expect(await !bed.state.resuming)
    // Time passes, so the next resume has a newest page to fetch.
    await bed.advance(by: .seconds(100))
    let ended = Mutex(false)
    let refresh = Task {
      await bed.sync.refresh()
      ended.withLock { $0 = true }
    }
    // The relays page their newest pages; none has answered yet.
    guard await spin(until: { await bed.state.resuming }) else { return }
    await bed.sync.drain()
    #expect(!ended.withLock { $0 }, "the refresh returned while its resume ran")
    await bed.settle()
    await refresh.value
    #expect(await !bed.state.resuming)
    let results = await bed.state.relays[Fix.relayA]?.resumeResults
    #expect(results == [.complete], "\(String(describing: results))")
  }

  /// The refresh marks the end of what its resume stored: every `storedEvents()` subscriber gets an empty batch after
  /// the batch with the newest note the resume fetched, so a timeline that reads up to it has the refresh's batches.
  @Test func refreshMarksTheEndOfWhatItStored() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 2)])
    await bed.discoverAndStart()
    let stream = await bed.sync.storedEvents()
    await bed.advance(by: .seconds(100))
    let newer = Fix.authors[0].sign(createdAt: bed.unixNow - 5, kind: 1, content: "fetched by the refresh")
    bed.network.store([newer], on: Fix.relayA)
    let refresh = Task { await bed.sync.refresh() }
    guard await spin(until: { await bed.state.resuming }) else { return }
    await bed.settle()
    _ = await refresh.value
    var beforeMark: [EventID] = []
    for await batch in stream {
      if batch.isEmpty { break }
      beforeMark += batch.map(\.id)
    }
    #expect(beforeMark.contains(newer.id), "the newest note came after the refresh's mark, or never")
  }

  /// A pull hears of a relay's answer while another one still says nothing, and what the first sent is stored by then.
  @Test func aPullHearsEachAnswerAsItComes() async throws {
    let bed = try SyncWorld.make(configure: [Fix.relayB: { $0.neverAnswer = true }])
    await bed.discoverAndStart()
    await bed.advance(by: .seconds(100))
    let newer = Fix.authors[0].sign(createdAt: bed.unixNow - 5, kind: 1, content: "fetched by the pull")
    bed.network.store([newer], on: Fix.relayA)
    let ended = Mutex(false)
    let answers = await bed.sync.pull()
    let (heard, hears) = AsyncStream.makeStream(of: RelayAnswers.self)
    let pull = Task {
      for await answers in answers { hears.yield(answers) }
      ended.withLock { $0 = true }
    }
    guard await spin(until: { await bed.state.resuming }) else { return }
    await bed.settle()
    for await answers in heard {
      #expect(answers.asked.contains(Fix.relayB) && !answers.answered.contains(Fix.relayB), "\(answers)")
      if answers.answered.contains(Fix.relayA) { break }
    }
    #expect(await bed.state.resuming, "every relay answered, or was given up")
    #expect(!ended.withLock { $0 })
    #expect(try await bed.sync.store.event(id: newer.id) != nil)
    await bed.advance(by: .seconds(60))
    await pull.value
  }

  /// Held paging is not a running resume: a refresh without a network path returns at once.
  @Test func aRefreshWithoutAPathReturnsAtOnce() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await bed.advance(by: .seconds(100))
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    await bed.sync.refresh()
    #expect(await !bed.state.resuming)
  }

  /// A refresh still waiting when the sync stops returns, and one after it returns at once; each still marks its end
  /// (a timeline shown on a sync a restart stopped waits for that mark).
  @Test func aRefreshEndsWhenTheSyncStops() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await bed.advance(by: .seconds(100))
    var batches = await bed.sync.storedEvents().makeAsyncIterator()
    let refresh = Task { await bed.sync.refresh() }
    guard await spin(until: { await bed.state.resuming }) else { return }
    await bed.sync.stop()
    _ = await refresh.value
    await bed.sync.refresh()
    // Both marks come (the suite's time limit ends a wait for one that never does).
    var marks = 0
    while marks < 2, let batch = await batches.next() {
      if batch.isEmpty { marks += 1 }
    }
    #expect(marks == 2)
  }

  /// Before the home sync starts there is nothing to resume: the refresh returns once its input was handled.
  @Test func aRefreshBeforeTheHomeSyncReturns() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.refresh()
    #expect(await !bed.state.resuming)
    #expect(await bed.sync.homeAuthors() == nil)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.sync.homeAuthors().map(Set.init) == Set((Fix.authors + [Fix.account]).map(\.publicKey)))
  }

  /// Refresh marks are numbered over the sync's life, so a timeline waits for its own: a pull
  /// and a gap load return the numbers of theirs, and a feed subscribed later says how many came before it.
  @Test func refreshMarksAreNumbered() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 30)])
    await bed.discoverAndStart()
    let first = await bed.sync.storedEventsCountingMarks()
    #expect(first.marksBefore == 0)
    let pull = Task { await bed.sync.refresh() }
    await bed.settle()
    #expect(await pull.value == 1)
    let gap = try #require(await bed.state.gaps.first)
    let fills = await bed.sync.calls.gapFillsAsked
    let fill = Task { await bed.sync.fillGap(gap) }
    // The fill reaches the shell before the relays are settled: a settle that ran before the task did would leave the
    // fill's pages unanswered, and the fill would wait for them for good.
    guard await spin(until: { await bed.sync.calls.gapFillsAsked > fills }) else { return }
    await bed.settle()
    #expect(await fill.value.mark == 2)
    let later = await bed.sync.storedEventsCountingMarks()
    #expect(later.marksBefore == 2)
    var marks = 0
    for await batch in first.events {
      if batch.isEmpty { marks += 1 }
      if marks == 2 { break }
    }
    #expect(marks == 2)
  }
}
