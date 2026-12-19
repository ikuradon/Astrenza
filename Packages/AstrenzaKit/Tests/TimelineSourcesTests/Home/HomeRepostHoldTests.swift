import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Content-sized rows" and "Reposts": while a repost's growth is held, nothing later its post gets
/// reaches its row, even a resolve that brings its layout back to the one the row shows; the release batch applies the
/// post as it then is, once, and measures the row.
@MainActor @Suite(.hangCap)
struct HomeRepostHoldTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  let carol = Fix.key(3)

  /// The tick the target's deletion arrives in.
  enum Deletion: String, CaseIterable, Sendable {
    /// A later tick of the momentum that holds the target's arrival.
    case duringMomentum
    /// The tick that releases the hold.
    case onRelease
  }

  /// The post row `row` shows.
  private func shown(_ source: HomeTimelineSource, _ row: TimelineRowID) -> HomePost? {
    guard case .post(let post)? = source.row(row)?.content else { return nil }
    return post
  }

  /// A list of a repost by Alice of Carol's `target`, not stored, above Bob's note; the list decelerates and the
  /// target arrives, held.
  private func heldRepost(of target: Event, mutant: HomeTimelineMutant? = nil) -> HeldRepost {
    let shared = Fix.event(alice, 100, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]])
    let other = Fix.event(bob, 90)
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start([shared, other], cut: false)
    recorder.tick(source)
    let hold = FakeHold()
    hold.band = [HomeTimelineSource.rowID(shared.id), HomeTimelineSource.rowID(other.id)]
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.receive([target])
    return HeldRepost(
      source: source, recorder: recorder, hold: hold, repost: shared.id, row: HomeTimelineSource.rowID(shared.id))
  }

  private struct HeldRepost {
    let source: HomeTimelineSource
    let recorder: SourceBatchRecorder
    let hold: FakeHold
    let repost: EventID
    let row: TimelineRowID
  }

  /// A visible repost shows its loading placeholder; its target arrives while the list decelerates and is held; the
  /// target's author deletes it before the release, so the repost's layout is the placeholder it shows again. The row
  /// keeps its loading placeholder through the momentum (no batch updates it), and the batch that ends the momentum
  /// draws "Deleted note" and measures the row, a net-zero change. The `heldGrowthShowsLaterResolve` mutant lets the
  /// deletion through mid-coast.
  @Test(arguments: [
    (Deletion.duringMomentum, nil), (.onRelease, nil),
    (.duringMomentum, HomeTimelineMutant.heldGrowthShowsLaterResolve),
  ])
  func aHeldTargetDeletedBeforeTheReleaseWaitsAndTheReleaseMeasuresTheRow(
    deletion: Deletion, mutant: HomeTimelineMutant?
  ) throws {
    let target = Fix.event(carol, 50)
    let held = heldRepost(of: target, mutant: mutant)
    let (source, recorder, hold, row) = (held.source, held.recorder, held.hold, held.row)
    let loading = try #require(shown(source, row))
    #expect(loading.card?.state == .loading)
    let moving = recorder.batches.count
    recorder.tick(source)
    #expect(source.changes.heldCount == 1)
    #expect(shown(source, row) == loading)
    let deleted = Fix.deletion(carol, 300, of: [target.id])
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
    #expect(shown(source, row) == loading)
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
    #expect(HomeTimelineSource.layout(of: final) == HomeTimelineSource.layout(of: loading))
    let after = recorder.batches.count
    recorder.tick(source)
    #expect(!recorder.batches.dropFirst(after).contains { $0.updatedIDs.contains(row) }, "applied twice")
  }

  /// A repost whose target's growth is held is itself deleted, its row off screen: its removal applies in the release
  /// batch, which measures nothing of the row it removes.
  @Test func aHeldRepostRemovedInTheReleaseBatchIsNotMeasured() {
    let held = heldRepost(of: Fix.event(carol, 50))
    let (source, recorder, hold, row) = (held.source, held.recorder, held.hold, held.row)
    recorder.tick(source)
    source.receive([Fix.deletion(alice, 200, of: [held.repost])])
    recorder.tick(source)
    #expect(source.changes.heldCount == 1)
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    let batch = recorder.batches.dropFirst(released).first
    #expect(batch?.removedIDs == [row])
    #expect(batch?.heightChanges[row] == nil)
    #expect(batch?.updatedIDs.contains(row) == false)
    #expect(source.row(row) == nil)
  }
}
