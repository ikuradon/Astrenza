import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import Observation
import Testing
import TimelineRows

@testable import TimelineSources

/// The names an account gives people (docs/spec.md, "Profile").
@MainActor @Suite(.hangCap)
struct PetnamesModelTests {
  private let bob = TestSigner(label: "petnames-model-bob").publicKey
  private let header = ProfileListState.headerRowID

  /// They would be lost for good: what is stored is not written over as long as it cannot be read.
  @Test func namesThatCouldNotBeReadAreNotSavedOver() async throws {
    let kept = Kept()
    let names = PetnamesModel(read: { try kept.stored.get() }, save: { kept.saved.append($0) })
    await names.load()
    #expect(!names.give("Uncle Bob", to: bob) && kept.saved.isEmpty && names.names == .none)

    var before = Petnames()
    before.give("Aunt Alice", to: TestSigner(label: "petnames-model-alice").publicKey)
    kept.stored = .success(try before.storedForm())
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

  /// "Show people as planets" reaches every list when it is switched, and what was chosen for the people stays. Only the
  /// person whose page a list is has their name there.
  @Test func everyListFollowsTheMask() async throws {
    let choice = Choice()
    let names = PetnamesModel(read: { nil }, save: { _ in }, mask: { choice.masks ? PeopleMask() : nil })
    await names.load()
    #expect(names.give("Uncle Bob", to: bob))
    let (everybody, page) = (Named(), Named())
    names.follow(everybody)
    names.follow(page, knowing: bob)
    #expect(everybody.names.shownName(of: bob) == "Uncle Bob")

    choice.masks = true
    while names.shown.mask == nil { await Task.yield() }
    let planet = try #require(PeopleMask().name(of: bob))
    #expect(everybody.names.shownName(of: bob) == planet && names.shown.shownName(of: bob) == planet)
    #expect(page.names.shownName(of: bob) == "Uncle Bob" && names.names.shownName(of: bob) == "Uncle Bob")
    let alice = TestSigner(label: "petnames-model-alice").publicKey
    #expect(page.names.shownName(of: alice) == PeopleMask().name(of: alice))

    choice.masks = false
    while names.shown.mask != nil { await Task.yield() }
    #expect(everybody.names == names.names && page.names == names.names)
  }
}

@MainActor @Observable
private final class Choice {
  var masks = false
}

@MainActor
private final class Named: NamesPeople {
  var names = Petnames.none
  func setPetnames(_ petnames: Petnames) { names = petnames }
}

@MainActor
private final class Kept {
  struct Broken: Error {}

  var stored: Result<Data?, any Error> = .failure(Broken())
  var saved: [Data] = []
}
