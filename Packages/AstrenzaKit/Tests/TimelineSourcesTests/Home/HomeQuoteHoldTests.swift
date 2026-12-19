import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Content-sized rows" and "Quote cards": while a quote card's growth is held, nothing later its post
/// gets reaches its row, even a resolve that brings its layout back to the one the row shows (the quoted note deleted
/// after it arrived); the release batch applies the post as it then is, once, and measures the row.
@MainActor @Suite(.hangCap)
struct HomeQuoteHoldTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  let carol = Fix.key(3)

  /// The tick the quoted note's deletion arrives in.
  enum Deletion: String, CaseIterable, Sendable {
    /// A later tick of the momentum that holds the note's arrival.
    case duringMomentum
    /// The tick that releases the hold.
    case onRelease
  }

  /// The post row `row` shows.
  private func shown(_ source: HomeTimelineSource, _ row: TimelineRowID) -> HomePost? {
    guard case .post(let post)? = source.row(row)?.content else { return nil }
    return post
  }

  /// A list of a quote by Alice of Carol's `quoted`, not stored, above Bob's note; the list decelerates.
  private func decelerating(quoting quoted: Event, mutant: HomeTimelineMutant?) -> Decelerating {
    let quoting = Fix.event(alice, 100, tags: [["q", quoted.id.hex]], content: "quoting")
    let other = Fix.event(bob, 90)
    let row = HomeTimelineSource.rowID(quoting.id)
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start([quoting, other], cut: false)
    recorder.tick(source)
    let hold = FakeHold()
    hold.band = [row, HomeTimelineSource.rowID(other.id)]
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    return Decelerating(source: source, recorder: recorder, hold: hold, row: row)
  }

  private struct Decelerating {
    let source: HomeTimelineSource
    let recorder: SourceBatchRecorder
    let hold: FakeHold
    let row: TimelineRowID
  }

  /// A visible quote by Alice of Carol's note, not stored, shows its small card; the note arrives while the list
  /// decelerates and is held; Carol deletes it before the release, so the quote's layout is the small card it shows
  /// again. The row keeps its small card through the momentum (no batch updates it), and the batch that ends the
  /// momentum draws the deleted note's line and measures the row, a net-zero change. The `heldGrowthShowsLaterResolve`
  /// mutant lets the deletion through mid-coast.
  @Test(arguments: [
    (Deletion.duringMomentum, nil), (.onRelease, nil),
    (.duringMomentum, HomeTimelineMutant.heldGrowthShowsLaterResolve),
  ])
  func aHeldNoteDeletedBeforeTheReleaseWaitsAndTheReleaseMeasuresTheRow(
    deletion: Deletion, mutant: HomeTimelineMutant?
  ) throws {
    let quoted = Fix.event(carol, 50, content: "the quoted note")
    let list = decelerating(quoting: quoted, mutant: mutant)
    let (source, recorder, hold, row) = (list.source, list.recorder, list.hold, list.row)
    let small = try #require(shown(source, row))
    #expect(HomeTimelineSource.layout(of: small).quote == .small)
    let moving = recorder.batches.count
    source.receive([quoted])
    recorder.tick(source)
    #expect(source.changes.heldCount == 1)
    #expect(shown(source, row) == small)
    let deleted = Fix.deletion(carol, 300, of: [quoted.id])
    if deletion == .duringMomentum {
      source.receive([deleted])
      recorder.tick(source)
      recorder.tick(source)
    }
    let coast = recorder.batches.dropFirst(moving)
    if mutant != nil {
      #expect(coast.contains { $0.updatedIDs.contains(row) })
      #expect(shown(source, row)?.card?.note?.isDeleted == true)
      return
    }
    #expect(!coast.contains { $0.updatedIDs.contains(row) || $0.heightChanges.keys.contains(row) })
    #expect(shown(source, row) == small)
    #expect(source.changes.heldCount == 1)
    hold.decelerating = false
    if deletion == .onRelease { source.receive([deleted]) }
    let released = recorder.batches.count
    recorder.tick(source)
    let batches = recorder.batches.dropFirst(released)
    #expect(batches.count == 1)
    #expect(batches.first?.updatedIDs.contains(row) == true)
    #expect(batches.first?.heightChanges.keys.sorted() == [row])
    #expect(batches.first?.heightChanges[row] == .some(nil))
    #expect(source.changes.heldCount == 0)
    let final = try #require(shown(source, row))
    #expect(final.card?.note?.isDeleted == true)
    #expect(HomeTimelineSource.layout(of: final) == HomeTimelineSource.layout(of: small))
    let after = recorder.batches.count
    recorder.tick(source)
    #expect(!recorder.batches.dropFirst(after).contains { $0.updatedIDs.contains(row) }, "applied twice")
  }
}
