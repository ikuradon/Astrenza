import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza

/// The replay feed's gap loads (decision 0002, UX-3 in the real-data mode of the local gate): a tap gets the trace's
/// load only for exactly the range it asked for, and a tap that arrives while a batch read waits takes its turn.
@MainActor @Suite(.hangCap)
struct HomeReplayFeedTests {
  /// A row keeps its lower bound when its gap narrows: a tap asking for the same lower bound with another upper bound
  /// is refused, so a narrower gap never takes a wider recorded load (posts outside the range it asked for), and the
  /// recorded load is still delivered for its own range afterwards.
  @Test func aTapForTheSameLowerBoundAndAnotherUpperBoundGetsNoLoad() async throws {
    let trace = try HomeReplayTrace.record(seed: 1).decoded()
    let range = try #require(trace.fills.first?.range)
    try #require(range.upperBound > range.lowerBound)
    let feed = try HomeReplayFeed(trace)
    _ = try await feed.batches(through: trace.duration)
    for other in [range.lowerBound...(range.upperBound - 1), range.lowerBound...(range.upperBound + 1)] {
      guard case .refused(let reason) = try await feed.fill(range: other) else {
        Issue.record("a tap for \(other) got the load of \(range)")
        continue
      }
      #expect(reason == "the next recorded gap load is of \(range), not of \(other)")
    }
    #expect(await feed.delivered == 0)
    #expect(try await feed.fill(range: range).fill?.range == range)
  }

  /// Holds every context read of a replay feed until it is opened, as a slow read waits: a tap can arrive meanwhile.
  actor ContextHold {
    private var isOpen = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var entered = 0

    func pass() async {
      entered += 1
      guard !isOpen else { return }
      await withCheckedContinuation { held.append($0) }
    }

    func open() {
      isOpen = true
      for continuation in held { continuation.resume() }
      held = []
    }
  }

  /// A tap on a gap row while a batch read waits for its context neither traps nor runs beside it: it waits its turn.
  /// After a read of the last batches it gets its load; while batches are still to replay it is refused with the
  /// reason, and no load is used up.
  @Test func aTapWhileABatchReadWaitsTakesItsTurn() async throws {
    let trace = try HomeReplayTrace.record(seed: 1).decoded()
    let range = try #require(trace.fills.first?.range)
    try #require(trace.frames.count >= 2)
    for (through, last) in [(trace.duration, true), (trace.frames[trace.frames.count / 2].at, false)] {
      let hold = ContextHold()
      let feed = try HomeReplayFeed(trace, beforeContextRead: { await hold.pass() })
      let reading = Task { try await feed.batches(through: through) }
      while await hold.entered == 0 { await Task.yield() }
      let tap = Task { try await feed.fill(range: range) }
      // The tap reached the feed while the batch read waits.
      while await feed.calls < 2 { await Task.yield() }
      #expect(await hold.entered == 1, "the tap's load started beside the batch read")
      await hold.open()
      let batches = try await reading.value
      let outcome = try await tap.value
      #expect(batches.last?.at == trace.frames.last { $0.at <= through }?.at)
      if last {
        #expect(outcome.fill?.range == range)
        #expect(await feed.delivered == 1)
      } else {
        guard case .refused(let reason) = outcome else {
          Issue.record("a tap with batches still to replay got a load")
          continue
        }
        #expect(reason.hasSuffix("batches of the trace are still to replay"), "\(reason)")
        #expect(await feed.delivered == 0)
      }
      #expect(await feed.calls == 0)
    }
  }
}
