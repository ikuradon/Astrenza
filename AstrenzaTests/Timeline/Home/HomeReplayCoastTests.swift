import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The home replay's fling coast (decision 0002, the real-data mode of the local gate): every attempt after the first
/// stores a spare top insert of the trace in its coast, so an earlier attempt that did not count and held the trace's
/// insert leaves the next attempt one to hold. The spare goes through the momentum hold like any top insert.
@MainActor @Suite(.hangCap)
struct HomeReplayCoastTests {
  /// Seed 1's trace with one batch only, its newest live note: the trace's only top insert.
  static func oneInsertTrace() throws -> (trace: HomeReplayTrace.Decoded, live: Event) {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    let follows = Set(recorded.authors)
    let live = try #require(
      recorded.frames.flatMap(\.events).filter { $0.kind == 1 && follows.contains($0.pubkey) }
        .max { $0.createdAt < $1.createdAt })
    try #require(recorded.coastInserts.count == HomeReplayTrace.coastInsertCount)
    let trace = try HomeReplayTrace(
      seed: 1, authors: recorded.authors, initial: recorded.initial, frames: [(at: 1_000, events: [live])],
      duration: recorded.duration, coastInserts: recorded.coastInserts
    ).decoded()
    return (trace, live)
  }

  /// What one attempt's coast did: the rows of the top inserts the list held and released at the stop, and the spare
  /// it stored.
  struct Attempt {
    var held = 0
    var released: [TimelineRowID] = []
    var spare: TimelineRowID?
  }

  /// The replay of one attempt's coast, as the harness feeds it (`feedLoop`, `replay`, `interactionFeedRate`): the list
  /// decelerates for `frames` frames, each frame replays what the coast says, then the list stops.
  @MainActor final class Coast {
    let feed: HomeReplayFeed
    let source: HomeTimelineSource
    let hold = FakeHold()
    var time: Int64 = 0
    var now = 1.0
    var batches: [TimelineApplyBatch] = []

    init(_ trace: HomeReplayTrace.Decoded) async throws {
      feed = try HomeReplayFeed(trace)
      source = HomeTimelineSource(authors: Set(trace.authors), diagnosticsName: "replay-coast")
      let page = try await feed.firstPage()
      source.start(page.events, context: page.context, cut: page.cut)
      source.growthHold = hold
      _ = source.addApplyObserver { [weak self] in self?.batches.append($0) }
      tick()
    }

    func tick() {
      now += 0.016
      source.tick(now: now)
    }

    func attempt(_ number: Int, rearms: Bool = true, frames: Int = 40) async throws -> Attempt {
      var coast = HomeReplayCoast(attempt: number, rearms: rearms)
      var stored: TimelineRowID?
      let start = source.changes.holdLog.items.count
      batches = []
      hold.decelerating = true
      tick()
      for _ in 0..<frames {
        let holdsInsert = source.changes.holdLog.items.count > start
        let steps = coast.steps(holdsInsert: holdsInsert, virtualTime: time, nextBatchAt: await feed.nextBatchTime)
        if steps > 0, time < feed.duration || coast.sparePending {
          if coast.takeSpare(), let spare = try await feed.coastInsert() {
            source.receive(spare.events, context: spare.context)
            stored = spare.events.first.map { TimelineRowID($0.id.hex) }
          }
          let target = HomeReplayClock.advance(time, by: steps, upTo: feed.duration)
          for batch in try await feed.batches(through: target) { source.receive(batch.events, context: batch.context) }
          time = max(time, target)
        }
        tick()
      }
      #expect(batches.allSatisfy { $0.insertedIDs.isEmpty }, "a top insert applied while the list decelerated")
      let held = source.changes.holdLog.items.dropFirst(start).filter { $0.kind == .insert }.count
      batches = []
      hold.decelerating = false
      tick()
      let released = batches.flatMap(\.insertedIDs)
      batches = []
      return Attempt(held: held, released: released, spare: stored)
    }
  }

  /// An attempt that does not count (a touch gap) holds the trace's only top insert; the next attempt, which counts,
  /// stores the first spare in its coast, holds it while the list decelerates and applies it in the release at the
  /// stop. Without spares (`rearms` false: the replay before them) that attempt finds no top insert left to hold.
  @Test(arguments: [true, false])
  func anAttemptThatDoesNotCountLeavesTheNextOneATopInsertToHold(rearms: Bool) async throws {
    let (trace, live) = try Self.oneInsertTrace()
    let coast = try await Coast(trace)
    let first = try await coast.attempt(1, rearms: rearms)
    #expect(first.held == 1 && first.released == [TimelineRowID(live.id.hex)] && first.spare == nil)
    let second = try await coast.attempt(2, rearms: rearms)
    if rearms {
      let spare = TimelineRowID(try #require(trace.coastInserts.first).id.hex)
      #expect(second.spare == spare)
      #expect(second.held == 1 && second.released == [spare], "the counted attempt held no top insert")
      #expect(await coast.feed.coastInsertsStored == 1)
      #expect(coast.source.rowIDs.first == spare)
    } else {
      #expect(second.held == 0 && second.released.isEmpty && second.spare == nil)
    }
  }

  /// Each attempt after the first stores the next spare, newer than the one before, so each is a top insert again.
  @Test func everyRepeatedAttemptHoldsASpareOfItsOwn() async throws {
    let (trace, _) = try Self.oneInsertTrace()
    let coast = try await Coast(trace)
    _ = try await coast.attempt(1)
    for number in 2...(HomeReplayTrace.coastInsertCount + 1) {
      let attempt = try await coast.attempt(number)
      let spare = TimelineRowID(trace.coastInserts[number - 2].id.hex)
      #expect(attempt.spare == spare && attempt.held == 1 && attempt.released == [spare], "attempt \(number)")
    }
    #expect(await coast.feed.coastInsertsStored == HomeReplayTrace.coastInsertCount)
    #expect(try await coast.feed.coastInsert() == nil)
  }

  /// A single attempt replays exactly as before: no spare, the trace's batches up to the next one, nothing once the
  /// list holds a top insert or the trace is spent. An attempt after the first asks for one frame step until it stored
  /// its spare, then replays the same way.
  @Test func aSingleAttemptReplaysTheTraceAsBefore() {
    let clock = { (time: Int64, next: Int64) in HomeReplayClock.steps(from: time, to: next) }
    var first = HomeReplayCoast(attempt: 1)
    #expect(!first.sparePending && !first.takeSpare())
    for (time, next) in [(Int64(0), Int64(1_000)), (30_000, 30_020), (30_000, 31_234), (62_950, 63_000)] {
      #expect(first.steps(holdsInsert: false, virtualTime: time, nextBatchAt: next) == clock(time, next))
      #expect(first.steps(holdsInsert: true, virtualTime: time, nextBatchAt: next) == 0)
    }
    #expect(first.steps(holdsInsert: false, virtualTime: 30_000, nextBatchAt: nil) == 0)
    var second = HomeReplayCoast(attempt: 2)
    #expect(second.steps(holdsInsert: false, virtualTime: 63_000, nextBatchAt: nil) == 1)
    #expect(second.steps(holdsInsert: true, virtualTime: 63_000, nextBatchAt: nil) == 0)
    #expect(second.takeSpare() && !second.takeSpare())
    #expect(second.steps(holdsInsert: false, virtualTime: 30_000, nextBatchAt: 31_234) == clock(30_000, 31_234))
    #expect(second.steps(holdsInsert: false, virtualTime: 63_000, nextBatchAt: nil) == 0)
    #expect(!HomeReplayCoast(attempt: 3, rearms: false).sparePending)
  }

  /// A trace whose relaunch note was altered after signing, or is an event the trace stores elsewhere, is the seed's
  /// set-up problem: `open` checks and verifies the relaunch's notes before any phase runs.
  @Test func aTraceWithABadRelaunchNoteIsAProblem() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    let note = try #require(recorded.relaunchInserts.first)
    let altered = Event(
      id: note.id, pubkey: note.pubkey, createdAt: note.createdAt, kind: note.kind, tags: note.tags,
      content: note.content + " (altered)", sig: note.sig)
    let spare = try #require(recorded.coastInserts.first)
    for (name, notes, expected) in [
      ("altered", [altered], "\(HomeReplayStore.Failure.unverified(note.id.hex))"),
      ("a spare", [spare], "relaunchInsert(index: 0"),
    ] {
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: recorded.frames,
        duration: recorded.duration, gapFrames: recorded.gapFrames, fills: recorded.fills,
        lookedUp: recorded.lookedUp, coastInserts: recorded.coastInserts, relaunchInserts: notes)
      guard case .problem(let problem) = try HomeReplayTests.open(trace, seed: 1) else {
        Issue.record("\(name): the trace opened")
        continue
      }
      #expect(problem.contains(expected), "\(name): \(problem)")
    }
  }

  /// A trace whose spare top insert was altered after signing, or is an event the trace stores elsewhere, is the seed's
  /// set-up problem: `open` checks and verifies the spares before any phase runs.
  @Test func aTraceWithABadSpareTopInsertIsAProblem() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    let spare = try #require(recorded.coastInserts.first)
    let altered = Event(
      id: spare.id, pubkey: spare.pubkey, createdAt: spare.createdAt, kind: spare.kind, tags: spare.tags,
      content: spare.content + " (altered)", sig: spare.sig)
    let stored = try #require(recorded.frames.flatMap(\.events).first { $0.kind == 1 })
    for (name, spares, expected) in [
      ("altered", [altered], "\(HomeReplayStore.Failure.unverified(spare.id.hex))"),
      ("stored", [stored], "coastInsert(index: 0"),
    ] {
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: recorded.frames,
        duration: recorded.duration, gapFrames: recorded.gapFrames, fills: recorded.fills,
        lookedUp: recorded.lookedUp, coastInserts: spares)
      guard case .problem(let problem) = try HomeReplayTests.open(trace, seed: 1) else {
        Issue.record("\(name): the trace opened")
        continue
      }
      #expect(problem.contains(expected), "\(name): \(problem)")
    }
  }
}
