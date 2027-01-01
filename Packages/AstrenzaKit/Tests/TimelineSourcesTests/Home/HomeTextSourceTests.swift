import HomeTimeline
import NostrKit
import StoreCore
import Synchronization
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

  /// "Always open content warnings" is turned on: nothing on the screen opens by itself, while a list and a post's page
  /// opened afterwards show what the warning covers below its words.
  @Test func whatIsOpenedAfterTheSwitchShowsWhatAWarningCovers() async throws {
    let opens = Mutex(false)
    var host = HomeSourceHost.manual()
    host.opensWarnings = { opens.withLock(\.self) }
    // Signed: a post's page reads it from a store.
    let covered = HomeMuteTests.note(100, by: HomeMuteTests.alice, [["content-warning", "spoiler"]])
    let row = HomeTimelineSource.rowID(covered.id)
    func opened() -> HomeTimelineSource {
      let source = HomeTimelineSource(authors: [covered.pubkey], host: host)
      source.start([covered], context: [], cut: false)
      source.tick(now: 1)
      return source
    }
    let before = opened()
    opens.withLock { $0 = true }
    before.tick(now: 2)
    #expect(shown(row, before)?.isCovered == true)
    let after = shown(row, opened())
    #expect(after?.isCovered == false && after?.contentWarning == "spoiler")
    let page = PostThreadSource()
    page.opensWarnings = { opens.withLock(\.self) }
    page.take(try await PostThreadFeed(store: PostThreadSourceTests.SharedStore([covered])).read(.id(covered.id)))
    #expect(page.post(covered.id)?.isCovered == false && page.post(covered.id)?.contentWarning == "spoiler")
  }
}
