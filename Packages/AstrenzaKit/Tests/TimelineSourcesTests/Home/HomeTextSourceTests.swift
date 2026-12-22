import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The changes of a row's text (docs/spec.md, "A post in a list"): a name that arrives and a revealed content warning
/// are declared height changes, so the list compensates them.
@MainActor @Suite(.hangCap)
struct HomeTextSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let carol = Fix.key(3)

  private func makeSource(_ page: [Event]) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = HomeTimelineSource(authors: [alice])
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, context: [], cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  /// The post the row shows, which a held change has not reached yet.
  private func shown(_ row: TimelineRowID, _ source: HomeTimelineSource) -> HomePost? {
    guard case .post(let post)? = source.row(row)?.content else { return nil }
    return post
  }

  /// Also while the list decelerates: it waits, like every growth, until the momentum ended.
  @Test func aNameThatArrivesIsADeclaredChangeAndWaitsForAMomentum() throws {
    let mentioning = Fix.event(alice, 100, content: "hi \(try NostrURI.uri(for: .npub(carol)))")
    let row = HomeTimelineSource.rowID(mentioning.id)
    let (source, recorder) = makeSource([mentioning, Fix.event(alice, 90)])
    let hold = FakeHold()
    hold.band = [row]
    source.growthHold = hold
    hold.decelerating = true
    source.receive([Fix.event(carol, 50, kind: 0, content: #"{"name":"Carol"}"#)])
    var before = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(before).allSatisfy { $0.updatedIDs.isEmpty })
    #expect(shown(row, source)?.mentionNames.isEmpty == true)
    hold.decelerating = false
    before = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(before).first?.heightChanges.keys.sorted() == [row])
    #expect(shown(row, source)?.mentionNames == [carol: "Carol"])
  }

  @Test func aRevealedContentWarningIsADeclaredChange() {
    let covered = Fix.event(alice, 100, tags: [["content-warning", "spoiler"]], content: "covered")
    let row = HomeTimelineSource.rowID(covered.id)
    let (source, recorder) = makeSource([covered, Fix.event(alice, 90)])
    let before = recorder.batches.count
    source.perform(.revealPost(covered.id))
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(before).first?.heightChanges.keys.sorted() == [row])
    #expect(shown(row, source)?.isCovered == false)
  }
}
