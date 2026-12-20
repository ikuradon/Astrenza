import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing

/// The replay trace of the real-data mode of the local gate (decision 0002, M2b-6b part 2): the UI test runner records
/// the world loop's store, and the app replays it.
struct HomeReplayTraceTests {
  /// The recorder is deterministic: a seed gives the same trace every time.
  @Test(arguments: [UInt64(1), 7, 20])
  func aSeedRecordsTheSameTrace(_ seed: UInt64) {
    #expect(HomeReplayTrace.record(seed: seed) == HomeReplayTrace.record(seed: seed))
  }

  /// The trace holds the store's contents before the sync and its batches after: initial events, batches in time order
  /// on the frame step, and the plan's time and the settle time covered.
  @Test func aTraceHoldsTheStoreBeforeAndItsBatchesAfter() throws {
    let trace = HomeReplayTrace.record(seed: 3)
    let plan = HomeWorldPlan(seed: 3)
    #expect(trace.seed == 3)
    #expect(trace.duration == HomeWorldPlan.duration + HomeReplayTrace.settle)
    #expect(trace.authors == HomeWorld.follows.map(\.hex))
    let decoded = try trace.decoded()
    #expect(decoded.initial.map(\.id) == plan.preloaded.map(\.id))
    #expect(!decoded.frames.isEmpty)
    #expect(decoded.frames.allSatisfy { $0.at % HomeReplayTrace.frameStep == 0 && !$0.events.isEmpty })
    #expect(decoded.frames.map(\.at) == decoded.frames.map(\.at).sorted())
    #expect(decoded.frames.last.map { $0.at <= trace.duration } == true)
  }

  /// The trace survives its file: encoded and decoded, the same events, each one byte for byte as signed.
  @Test func aTraceRoundTripsThroughJSON() throws {
    let trace = HomeReplayTrace.record(seed: 5)
    let read = try JSONDecoder().decode(HomeReplayTrace.self, from: JSONEncoder().encode(trace))
    #expect(read == trace)
    let events = try read.decoded().frames.flatMap(\.events)
    var world = HomeWorld(plan: HomeWorldPlan(seed: 5))
    world.start()
    var stored: [Event] = []
    var time: Int64 = 0
    while time < trace.duration {
      time += HomeReplayTrace.frameStep
      stored += world.advance(to: time)
    }
    #expect(events.map(\.rawJSON) == stored.map(\.rawJSON))
  }

  /// A trace whose times are out of bounds is refused before anything is parsed, so the replay's clock never meets
  /// them: the largest time, a negative time or duration, frames out of order or at one time, a frame after the
  /// duration, a duration over the bound. The bounds themselves are accepted.
  @Test func aTraceWithTimesOutOfBoundsIsRefused() {
    let bound = HomeReplayTrace.maximumDuration
    func trace(_ times: [Int64], through duration: Int64) -> HomeReplayTrace {
      HomeReplayTrace(seed: 1, authors: [], initial: [], frames: times.map { (at: $0, events: []) }, duration: duration)
    }
    let cases: [(trace: HomeReplayTrace, error: HomeReplayTrace.DecodingError)] = [
      (trace([.max], through: .max), .duration(.max)),
      (trace([50, .max], through: 1_000), .frameTime(index: 1, at: .max)),
      (trace([-50], through: 1_000), .frameTime(index: 0, at: -50)),
      (trace([50], through: -1), .duration(-1)),
      (trace([100, 50], through: 1_000), .frameTime(index: 1, at: 50)),
      (trace([50, 50], through: 1_000), .frameTime(index: 1, at: 50)),
      (trace([50, 1_050], through: 1_000), .frameTime(index: 1, at: 1_050)),
      (trace([50], through: bound + 1), .duration(bound + 1)),
    ]
    for (trace, error) in cases {
      #expect(throws: error) { try trace.decoded() }
    }
    #expect(throws: Never.self) { try trace([0, bound], through: bound).decoded() }
  }

  /// Every trace the recorder writes is within the bounds.
  @Test(arguments: [UInt64(1), 7, 20])
  func aRecordedTraceIsWithinTheBounds(_ seed: UInt64) throws {
    let trace = HomeReplayTrace.record(seed: seed)
    try trace.checkTimes()
    #expect(trace.duration <= HomeReplayTrace.maximumDuration)
  }

  /// The trace holds a spare top insert for each attempt after the first a fling step may make: a kind 1 note of a
  /// home author, newer than every other event of the trace and than the spare before it.
  @Test(arguments: [UInt64(1), 7, 20])
  func aTraceHoldsASpareTopInsertForEachRepeatedFlingAttempt(_ seed: UInt64) throws {
    let decoded = try HomeReplayTrace.record(seed: seed).decoded()
    let spares = decoded.coastInserts
    #expect(spares.count == HomeReplayTrace.coastInsertCount)
    let others =
      decoded.initial + decoded.frames.flatMap(\.events) + decoded.fills.flatMap { $0.batches.flatMap(\.self) }
      + decoded.lookedUp
    let newest = try #require(others.map(\.createdAt).max())
    #expect(spares.allSatisfy { $0.kind == 1 && HomeWorld.follows.contains($0.pubkey) })
    #expect(spares.map(\.createdAt) == spares.indices.map { newest + 1 + Int64($0) })
    #expect(Set(spares.map(\.id)).isDisjoint(with: others.map(\.id)))
  }

  /// Spare top inserts out of bounds are refused before playback: too many, a note of another kind, a note of no home
  /// author, a note another part of the trace holds, a note not newer than every other event, and spares out of order.
  @Test func aSpareTopInsertOutOfBoundsIsRefused() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    let spares = recorded.coastInserts
    try #require(spares.count == HomeReplayTrace.coastInsertCount)
    let profile = try #require(recorded.initial.first { $0.kind == 0 })
    let stranger = try #require(recorded.lookedUp.first)
    let frameIndex = try #require(recorded.frames.firstIndex { frame in frame.events.contains { $0.kind == 1 } })
    let live = try #require(recorded.frames[frameIndex].events.first { $0.kind == 1 })
    var withoutLive = recorded.frames
    withoutLive[frameIndex].events.removeAll { $0.id == live.id }
    let cases = [
      Case(name: "too many", frames: recorded.frames, notes: spares + [spares[0]], index: spares.count + 1),
      Case(name: "a profile", frames: recorded.frames, notes: [profile], index: 0),
      Case(name: "a stranger's note", frames: recorded.frames, notes: [spares[0], stranger], index: 1),
      Case(name: "a note of a batch", frames: recorded.frames, notes: [live], index: 0),
      Case(
        name: "a note not newer than the trace", frames: withoutLive.filter { !$0.events.isEmpty }, notes: [live],
        index: 0),
      Case(name: "spares out of order", frames: recorded.frames, notes: [spares[1], spares[0]], index: 1),
    ]
    for item in cases {
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: item.frames,
        duration: recorded.duration, gapFrames: recorded.gapFrames, fills: recorded.fills,
        lookedUp: recorded.lookedUp, coastInserts: item.notes)
      do {
        _ = try trace.decoded()
        Issue.record("\(item.name): the trace decoded")
      } catch {
        guard case .coastInsert(let index, _) = error else {
          Issue.record("\(item.name): \(error)")
          continue
        }
        #expect(index == item.index, "\(item.name)")
      }
    }
  }

  /// The trace holds the relaunch's notes: kind 1 notes of the home authors, more than the window reads above the saved
  /// post, newer than every other event of the trace (the spare top inserts included) and than the note before them.
  @Test(arguments: [UInt64(1), 20])
  func aTraceHoldsTheRelaunchsNotesAboveEverythingElse(_ seed: UInt64) throws {
    let decoded = try HomeReplayTrace.record(seed: seed).decoded()
    let notes = decoded.relaunchInserts
    #expect(notes.count == HomeReplayTrace.relaunchInsertCount)
    #expect(notes.count > 600, "the window reads 500 posts above the saved one and the newest 100")
    let others =
      decoded.initial + decoded.frames.flatMap(\.events) + decoded.fills.flatMap { $0.batches.flatMap(\.self) }
      + decoded.lookedUp + decoded.coastInserts
    let newest = try #require(others.map(\.createdAt).max())
    #expect(notes.allSatisfy { $0.kind == 1 && HomeWorld.follows.contains($0.pubkey) })
    #expect(notes.map(\.createdAt) == notes.indices.map { newest + 1 + Int64($0) })
    #expect(Set(notes.map(\.id)).isDisjoint(with: others.map(\.id)))
  }

  /// The relaunch's notes out of bounds are refused before playback: too many, a note of another kind, a note of no
  /// home author, a spare top insert again, a note not newer than the rest of the trace, and notes out of order.
  @Test func aRelaunchNoteOutOfBoundsIsRefused() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    let notes = recorded.relaunchInserts
    let spare = try #require(recorded.coastInserts.last)
    let profile = try #require(recorded.initial.first { $0.kind == 0 })
    let stranger = try #require(recorded.lookedUp.first)
    let frameIndex = try #require(recorded.frames.firstIndex { frame in frame.events.contains { $0.kind == 1 } })
    let live = try #require(recorded.frames[frameIndex].events.first { $0.kind == 1 })
    var withoutLive = recorded.frames
    withoutLive[frameIndex].events.removeAll { $0.id == live.id }
    let framesWithoutLive = withoutLive.filter { !$0.events.isEmpty }
    let cases = [
      Case(name: "too many", frames: recorded.frames, notes: notes + [notes[0]], index: notes.count + 1),
      Case(name: "a profile", frames: recorded.frames, notes: [profile], index: 0),
      Case(name: "a stranger's note", frames: recorded.frames, notes: [notes[0], stranger], index: 1),
      Case(name: "a spare top insert", frames: recorded.frames, notes: [spare], index: 0),
      // The live note leaves the frames, where it would be a duplicate, and comes back as a relaunch note.
      Case(name: "a note not newer than the trace", frames: framesWithoutLive, notes: [live], index: 0),
      Case(name: "notes out of order", frames: recorded.frames, notes: [notes[1], notes[0]], index: 1),
    ]
    for item in cases {
      let (frames, relaunchNotes) = (item.frames, item.notes)
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: frames,
        duration: recorded.duration, gapFrames: recorded.gapFrames, fills: recorded.fills,
        lookedUp: recorded.lookedUp, coastInserts: recorded.coastInserts, relaunchInserts: relaunchNotes)
      do {
        _ = try trace.decoded()
        Issue.record("\(item.name): the trace decoded")
      } catch {
        guard case .relaunchInsert(let index, _) = error else {
          Issue.record("\(item.name): \(error)")
          continue
        }
        #expect(index == item.index, "\(item.name)")
      }
    }
  }

  /// A trace whose event does not parse is refused.
  @Test func aBrokenEventIsRefused() {
    let trace = HomeReplayTrace(seed: 1, authors: [], initial: [], frames: [], duration: 0)
    var data = try? JSONEncoder().encode(trace)
    if let text = data.flatMap({ String(validating: $0, as: UTF8.self) }) {
      data = Data(text.replacingOccurrences(of: "\"initial\":[]", with: "\"initial\":[\"{}\"]").utf8)
    }
    let broken = data.flatMap { try? JSONDecoder().decode(HomeReplayTrace.self, from: $0) }
    #expect(broken?.initial == ["{}"])
    #expect(throws: HomeReplayTrace.DecodingError.self) { try broken?.decoded() }
  }

  /// Notes a trace holds out of bounds, the frames it holds them with, and the index of the first refused note.
  struct Case {
    let name: String
    var frames: [(at: Int64, events: [Event])]
    let notes: [Event]
    let index: Int
  }
}
