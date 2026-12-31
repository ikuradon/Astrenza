import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The home replay's note lookups (decision 0002, "Reposts", in the real-data mode of the local gate): the trace holds
/// the notes only a lookup stores (`HomeReplayTrace.lookedUp`), checked when the replay opens it, and the replay stores
/// one when the source asks for it, so a repost shown with its placeholder draws its target, a declared growth.
@MainActor @Suite(.hangCap)
struct HomeReplayLookupTests {
  /// The recorded trace with `lookedUp` in place of its own.
  static func trace(_ recorded: HomeReplayTrace.Decoded, lookedUp: [Event]) -> HomeReplayTrace {
    HomeReplayTrace(
      seed: recorded.seed, authors: recorded.authors, initial: recorded.initial, frames: recorded.frames,
      duration: recorded.duration, gapFrames: recorded.gapFrames, fills: recorded.fills, lookedUp: lookedUp)
  }

  /// Looked-up notes out of bounds are the seed's set-up problem, found when the trace opens, never a trap: more than
  /// the bound, a note held twice, a note another part of the trace holds (playback would store it twice), an event
  /// that is not a kind 1 note, and a note altered after signing. The recorded trace opens.
  @Test func aTraceWithLookedUpNotesOutOfBoundsIsAProblemAtOpen() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    let notes = recorded.lookedUp
    let note = try #require(notes.first)
    let scheduled = recorded.frames.flatMap(\.events)
    let stored = try #require(scheduled.first { $0.kind == 1 })
    let repost = try #require(scheduled.first { $0.kind == 6 })
    let altered = Event(
      id: note.id, pubkey: note.pubkey, createdAt: note.createdAt, kind: note.kind, tags: note.tags,
      content: note.content + " (altered)", sig: note.sig)
    // Each case: its name, the looked-up notes, and what the problem names.
    let cases: [String: ([Event], String)] = [
      "too many": (
        Array(repeating: note, count: HomeReplayTrace.maximumLookedUp + 1),
        "\(HomeReplayTrace.DecodingError.lookedUp(index: HomeReplayTrace.maximumLookedUp + 1, "more than 1024 notes"))"
      ),
      "held twice": (notes + [note], "is held twice"),
      "held by a batch": (notes + [stored], "is held twice"),
      "a repost": (notes + [repost], "kind 6, not a note"),
      "altered": ([altered] + notes.dropFirst(), "\(HomeReplayStore.Failure.unverified(note.id.hex))"),
    ]
    for (name, (lookedUp, expected)) in cases.sorted(by: { $0.key < $1.key }) {
      guard case .problem(let problem) = try HomeReplayTests.open(Self.trace(recorded, lookedUp: lookedUp), seed: 1)
      else {
        Issue.record("\(name): the trace opened")
        continue
      }
      #expect(problem.hasPrefix("the trace for seed 1 could not be read: "), "\(name): \(problem)")
      #expect(problem.contains(expected), "\(name): \(problem)")
    }
    guard case .feed(let feed) = try HomeReplayTests.open(Self.trace(recorded, lookedUp: notes), seed: 1) else {
      Issue.record("the recorded trace did not open")
      return
    }
    #expect(feed.lookedUpIDs == Set(notes.map(\.id)))
  }

  /// A lookup of a note only a lookup stores stores it once, with its context, and the repost that waited for it with
  /// its placeholder draws it: its row's layout changes, which the source declares. Other ids store nothing.
  @Test func aLookupStoresItsNoteOnceAndTheRepostDrawsIt() async throws {
    let recorded = HomeReplayTrace.record(seed: 1)
    let trace = try recorded.decoded()
    let feed = try HomeReplayFeed(trace)
    let source = HomeTimelineSource(authors: Set(feed.authors), diagnosticsName: "replay-lookup")
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    let page = try await feed.firstPage()
    source.start(page.events, context: page.context, cut: page.cut)
    for batch in try await feed.batches(through: trace.duration) {
      source.receive(batch.events, context: batch.context)
    }
    source.tick(now: 1)
    let waiting = source.rowIDs.compactMap { row -> (row: TimelineRowID, target: EventID)? in
      guard case .repost(let name?, _, nil)? = source.post(row)?.body, let target = name.id,
        feed.lookedUpIDs.contains(target)
      else {
        return nil
      }
      return (row, target)
    }
    let (row, target) = try #require(waiting.first, "no repost shown waits for a note only a lookup stores")
    let stranger = try #require(trace.frames.flatMap(\.events).first { $0.kind == 1 }?.id)
    let lookedUp = try #require(try await feed.lookUp([stranger, target]))
    #expect(lookedUp.events.map(\.id) == [target])
    #expect(try await feed.lookUp([target]) == nil, "the note was stored twice")
    #expect(try await feed.lookUp([stranger]) == nil, "an id the trace does not hold for lookups stored something")
    batches = []
    source.receive(lookedUp.events, context: lookedUp.context)
    source.tick(now: 2)
    #expect(source.post(row)?.repostedPost?.id == target)
    #expect(batches.contains { $0.heightChanges.keys.contains(row) }, "the repost's growth was not declared")
  }

  /// The replay's resolver feed answers a note's job only for a note only a lookup stores; the first such note a repost
  /// on the list waits for is parked for the fling's coast, the others are due 0.3-3 s after they were asked, and after
  /// the fling nothing is parked.
  @Test func theReplayAnswersALookedUpNoteAndParksTheFirstForTheCoast() {
    let notes = (0..<3).map { HomeFixtures.event(HomeFixtures.key(9), 10 + Int64($0)).id }
    let previews = HomeReplayPreviews()
    previews.lookedUp = Set(notes.prefix(2))
    previews.growsCard = { _ in .repost }
    previews.send(.window(visible: notes.map { .note(.id($0)) }, ahead: []))
    #expect(previews.due(by: 3_000).notes == [notes[1]])
    let coast = previews.coast()
    #expect(coast.notes == [notes[0]] && coast.results.isEmpty)
    #expect(previews.coast().isEmpty)
    previews.send(.window(visible: notes.map { .note(.id($0)) }, ahead: []))
    #expect(previews.due(by: 1_000_000).isEmpty, "a note was answered twice, or one no lookup stores")
    #expect(previews.answered == 2)

    let later = HomeReplayPreviews()
    later.lookedUp = Set(notes)
    later.growsCard = { _ in .repost }
    later.stopParking(at: 0)
    later.send(.window(visible: [.note(.id(notes[2]))], ahead: []))
    #expect(later.coast().isEmpty)
    #expect(later.due(by: 3_000).notes == [notes[2]])
  }

  /// A repost's note and a quote card's are parked apart: the coast receives the first each kind waits for, so one
  /// fling can hold both growths.
  @Test func theFirstNoteOfEachKindOfCardIsParked() {
    let notes = (0..<4).map { HomeFixtures.event(HomeFixtures.key(9), 20 + Int64($0)).id }
    let previews = HomeReplayPreviews()
    previews.lookedUp = Set(notes)
    previews.growsCard = { $0 == notes[0] || $0 == notes[2] ? .quote : .repost }
    previews.send(.window(visible: notes.map { .note(.id($0)) }, ahead: []))
    #expect(previews.coast().notes == [notes[1], notes[0]])
    #expect(previews.due(by: 3_000).notes == [notes[2], notes[3]])
  }
}
