import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import Synchronization
import Testing
import TimelineRows

@testable import TimelineSources

/// The names an account gives people (docs/spec.md, "Profile").
@MainActor @Suite(.hangCap)
struct PetnamesModelTests {
  private struct Broken: Error {}

  private let bob = TestSigner(label: "petnames-model-bob").publicKey
  private let header = ProfileListState.headerRowID

  /// They would be lost for good: what is stored is not written over as long as it cannot be read.
  @Test func namesThatCouldNotBeReadAreNotSavedOver() async throws {
    let stored = Mutex<Result<Data?, any Error>>(.failure(Broken()))
    let kept = Kept()
    let names = PetnamesModel(read: { try stored.withLock { try $0.get() } }, save: { kept.saved.append($0) })
    await names.load()
    #expect(!names.give("Uncle Bob", to: bob) && kept.saved.isEmpty && names.names == .none)

    var before = Petnames()
    before.give("Aunt Alice", to: TestSigner(label: "petnames-model-alice").publicKey)
    let data = try before.storedForm()
    stored.withLock { $0 = .success(data) }
    await names.load()
    #expect(names.names == before && names.give("Uncle Bob", to: bob))
    #expect(try Petnames(stored: #require(kept.saved.last)).people == before.people.union([bob]))
  }

  /// A list hears of it, also of the names there were before it. The line that comes into a profile's header changes its
  /// height: declared, and not while the list decelerates.
  @Test func aListIsToldAndDeclaresWhatGrows() async throws {
    let names = PetnamesModel(read: { nil }, save: { _ in })
    await names.load()
    #expect(names.give("Uncle Bob", to: bob))
    let source = HomeTimelineSource(profile: ProfileHeader(author: bob), tab: .replies)
    let recorder = ProfileRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    names.follow(source)
    let post = HomeFixtures.event(bob, 100)
    source.start([post], cut: false)
    recorder.tick(source)
    func shown() -> [String?] {
      guard case .profileHeader(let row)? = source.row(header)?.content else { return [] }
      return [row.header.profile?.name, source.post(HomeTimelineSource.rowID(post.id))?.profile?.name]
    }
    #expect(shown() == ["Uncle Bob", "Uncle Bob"])

    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    #expect(names.give("", to: bob))
    recorder.tick(source)
    #expect(shown().first == "Uncle Bob", "the header became lower during a momentum")
    hold.decelerating = false
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges[header] == .some(nil), "measured in the batch")
    #expect(shown() == [nil, nil])
  }
}

@MainActor
private final class Kept {
  var saved: [Data] = []
}
