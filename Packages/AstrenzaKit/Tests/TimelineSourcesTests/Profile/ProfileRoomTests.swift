import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The room a profile's header has for a bio (docs/spec.md, "Profile"): as much as it needs, and what comes late does not
/// move what is being read.
@MainActor @Suite(.hangCap)
struct ProfileRoomTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let header = ProfileListState.headerRowID

  @MainActor private struct Profile {
    let list: HomeTimelineSource
    let recorder = ProfileRecorder()
    let hold = FakeHold()

    func tick() { recorder.tick(list) }

    var room: ProfileRoom? {
      guard case .profileHeader(let row) = list.row(ProfileListState.headerRowID)?.content else { return nil }
      return row.room
    }
    /// The last batch says that the header's height changed.
    var isDeclared: Bool { recorder.batches.last?.heightChanges.keys.contains(ProfileListState.headerRowID) == true }
  }

  /// Alice's profile with the header on screen, as it opens while the relays are asked.
  private func open(_ stored: [Event], tab: ProfileListTab = .posts, by reader: PublicKey? = nil) -> Profile {
    var known = ProfileHeader(author: alice, reader: reader)
    _ = known.ingest(stored)
    known.isAwaited = true
    let profile = Profile(list: HomeTimelineSource(profile: known, tab: tab))
    profile.list.addApplyObserver { [recorder = profile.recorder] in recorder.batches.append($0) }
    profile.hold.onScreen = true
    profile.list.growthHold = profile.hold
    profile.list.start([Fix.event(alice, 300), Fix.event(alice, 200)], cut: false)
    profile.tick()
    return profile
  }

  private func named(_ second: Int64, _ more: String = "") -> Event {
    Fix.event(alice, second, kind: 0, content: #"{"name":"Alice"\#(more)}"#)
  }

  private let nothing = ProfileRoom.fitting(ProfileBio(), facts: 0)

  @Test func onlyAProfileNeverSeenKeepsRoom() {
    #expect(open([named(10)]).room == nothing)
    let written = named(10, #","about":"On the moon","website":"https://example.com/","lud16":"alice@example.com""#)
    #expect(open([written]).room == .fitting(ProfileBio("On the moon"), facts: 2))
    #expect(open([]).room == .kept)
  }

  /// The relays know of no bio: what was kept for one goes while nobody has touched the list.
  @Test func whatWasKeptIsGivenBackAtTheAnswer() {
    for answer in [[], [named(10)]] {
      let profile = open([])
      profile.list.headerAnswered(answer)
      profile.tick()
      #expect(profile.room == nothing && profile.isDeclared)
    }
  }

  @Test func aLateBioWaitsForWhoeverTouchedTheList() {
    let bio = named(20, #","about":"On the moon""#)
    let fitting = ProfileRoom.fitting(ProfileBio("On the moon"), facts: 0)

    let opening = open([named(10)])
    opening.list.receive([bio])
    opening.tick()
    #expect(opening.room == fitting && opening.isDeclared)

    let profile = open([named(10)])
    profile.list.restoredReferenceEnded(.touch)
    profile.list.receive([bio])
    profile.tick()
    #expect(profile.room == nothing && !profile.isDeclared)
    // The header as it stands goes along to another of the four lists, and the wait with it.
    let other = open([named(10), bio], tab: .replies)
    other.list.takeHeader(asIn: profile.list)
    other.tick()
    #expect(other.room == nothing && other.isDeclared)

    // Off the screen it may, but not while the list decelerates.
    (profile.hold.onScreen, profile.hold.decelerating) = (false, true)
    profile.tick()
    #expect(profile.room == nothing)
    profile.hold.decelerating = false
    profile.tick()
    #expect(profile.room == fitting && profile.isDeclared)

    // Whoever pulls asks for it.
    other.list.refresh()
    other.tick()
    #expect(other.room == fitting)
  }

  /// One's own profile changes under the eyes of its owner when they just wrote it, and not for what the relays bring:
  /// the name of somebody in the bio, a first profile on a new phone, one written with another app.
  @Test func ofOnesOwnOnlyWhatIsAskedForShowsAtOnce() throws {
    let bob = Fix.key(2)
    let bio = "With \(try NostrURI.uri(for: .npub(bob)))"
    for (stored, late) in [
      ([named(10, #","about":"\#(bio)""#)], Fix.profile(bob, 5, name: "Bob")), ([], named(10)),
      ([named(10)], named(20, #","about":"On the moon""#)),
    ] {
      let profile = open(stored, by: alice)
      let room = profile.room
      profile.list.restoredReferenceEnded(.touch)
      profile.list.receive([late])
      profile.list.headerAnswered([])
      profile.tick()
      #expect(profile.room == room && !profile.isDeclared)
      profile.list.askForRoom()
      profile.tick()
      #expect(profile.room != room && profile.isDeclared)
    }
  }
}
