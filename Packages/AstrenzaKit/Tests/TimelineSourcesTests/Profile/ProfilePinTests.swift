import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing
import TimelineRows

@testable import TimelineSources

/// The posts a person pinned (docs/spec.md, "Profile"): the newest pin above their posts, the others counted under it.
@MainActor @Suite(.hangCap)
struct ProfilePinTests {
  typealias Store = PostThreadSourceTests.SharedStore
  let author = TestSigner(label: "pin-alice")
  var alice: PublicKey { author.publicKey }
  let header = ProfileListState.headerRowID
  let pinned = HomeTimelineSource.pinRowID
  let end = HomeTimelineSource.gapRowID

  private func note(_ second: Int64, _ text: String = "a post") -> Event {
    author.sign(createdAt: second, kind: 1, content: text)
  }

  private func pins(_ second: Int64, _ posts: [EventID]) -> Event {
    author.sign(
      createdAt: second, kind: PinList.kind, tags: posts.map { ["e", $0.hex, "wss://pins.example.com"] }, content: "")
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  private struct Profile {
    let list: HomeTimelineSource
    let recorder = ProfileRecorder()
    let hold = FakeHold()

    @MainActor func tick() { recorder.tick(list) }
  }

  /// Alice's profile as it opens with `posts` stored, and a list whose every place is on screen.
  private func open(_ posts: [Event], mutes: MuteRules = .none) -> Profile {
    let list = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .posts, mutes: mutes, host: .manual())
    let profile = Profile(list: list)
    list.addApplyObserver { [recorder = profile.recorder] in recorder.batches.append($0) }
    profile.hold.onScreen = true
    list.growthHold = profile.hold
    list.start(posts, cut: false, muted: mutes.verdict(on: posts))
    return profile
  }

  /// Whoever wrote them. Only notes are pinned posts: a picture post another app pinned is none.
  @Test func theNewestPinStandsAboveThePostsAndTheOthersBehindIt() async throws {
    let posts = [note(300), note(200), note(100)]
    let bob = TestSigner(label: "pin-bob")
    let bobs = bob.sign(createdAt: 250, kind: 1, content: "not hers")
    let picture = author.sign(createdAt: 240, kind: 20, content: "a picture")
    let unknown = [note(50), bob.sign(createdAt: 40, kind: 1, content: "not here")]
    let quoting = note(20, "an old post")
    var pinning = pins(
      400, [picture.id, quoting.id, posts[1].id, unknown[0].id, quoting.id, bobs.id, posts[2].id]
    ).tags
    pinning.append(["e", unknown[1].id.hex, "wss://bob.example.com", bob.publicKey.hex])
    let list = author.sign(createdAt: 400, kind: PinList.kind, tags: pinning, content: "")
    let feed = ProfileFeed(
      store: Store(posts + [bobs, picture, quoting, pins(10, [posts[0].id]), list]), subject: .author(alice))
    let read = try await feed.pins()
    #expect(read.page.events == [posts[2], bobs, quoting, posts[1]], "newest first, each once")
    #expect(Set(read.missing.keys) == Set(unknown.map(\.id)))
    #expect(read.missing[unknown[0].id]?.explicit == ["wss://pins.example.com"])
    #expect(read.missing[unknown[0].id]?.author == alice)
    #expect(read.missing[unknown[1].id]?.explicit == ["wss://bob.example.com"])
    #expect(read.missing[unknown[1].id]?.author == bob.publicKey)
    // What fills a place, or takes a post back, is worth another look; what somebody else says of it is not.
    func deletion(by signer: TestSigner) -> Event {
      signer.sign(createdAt: 500, kind: 5, tags: [["e", bobs.id.hex]], content: "")
    }
    #expect(read.concerns([unknown[1]]) && read.concerns([deletion(by: bob)]))
    #expect(!read.concerns([deletion(by: author), posts[0]]))

    let profile = open(posts)
    profile.list.setPins(read)
    profile.tick()
    #expect(profile.list.rowIDs == [header, pinned] + ids(posts) + [end], "the post stays in its own place too")
    #expect(profile.list.post(pinned)?.repostedPost?.id == posts[2].id)
    #expect(profile.list.post(pinned)?.morePins == 3)

    let behind = PinnedPostsSource()
    behind.take(read)
    #expect(behind.pins == [bobs.id, quoting.id, posts[1].id])
  }

  /// What is being read stays: a pin that comes after the reader touched the profile waits until its place is off
  /// screen, or for a pull. Before that the profile is still opening, and the pin goes in.
  @Test func aLatePinWaitsOnceTheReaderTouchedTheProfile() async throws {
    let posts = [note(300), note(200)]
    let read = try await ProfileFeed(store: Store(posts + [pins(400, [posts[1].id])]), subject: .author(alice)).pins()

    let opening = open(posts)
    opening.tick()
    opening.list.setPins(read)
    opening.tick()
    #expect(opening.list.rowIDs == [header, pinned] + ids(posts) + [end])

    let profile = open(posts)
    profile.tick()
    profile.list.restoredReferenceEnded(.touch)
    profile.list.setPins(read)
    profile.tick()
    #expect(profile.list.rowIDs == [header] + ids(posts) + [end])
    profile.hold.onScreen = false
    profile.tick()
    #expect(profile.list.rowIDs == [header, pinned] + ids(posts) + [end])
  }

  /// A pin on screen is read like any post: a newer one does not take its place, nor does the row go, before it is off
  /// screen or a pull. Nor does the first one go in when the newest posts arrive.
  @Test func aNewerPinWaitsWhileTheOneShownIsOnScreen() async throws {
    let posts = [note(300), note(200), note(100)]
    func read(_ pinned: Event...) async throws -> ProfilePins {
      let list = pinned.isEmpty ? [] : [pins(400, pinned.map(\.id))]
      return try await ProfileFeed(store: Store(posts + list), subject: .author(alice)).pins()
    }
    let profile = open(posts)
    func shown(after pins: ProfilePins?) -> EventID? {
      if let pins { profile.list.setPins(pins) }
      profile.tick()
      return profile.list.post(pinned)?.repostedPost?.id
    }
    #expect(shown(after: nil) == nil)
    profile.list.restoredReferenceEnded(.touch)

    #expect(shown(after: try await read(posts[2])) == nil)
    profile.list.showWaitingChanges()
    #expect(shown(after: nil) == nil && !profile.list.rowIDs.contains(pinned), "the newest posts arrived, no pull")
    profile.list.showWaitingPins()
    #expect(shown(after: nil) == posts[2].id)

    #expect(shown(after: try await read(posts[2], posts[1])) == posts[2].id)
    profile.list.showWaitingChanges()
    #expect(shown(after: nil) == posts[2].id)
    profile.hold.onScreen = false
    #expect(shown(after: nil) == posts[1].id)

    profile.hold.onScreen = true
    #expect(shown(after: try await read()) == posts[1].id)
    #expect(profile.list.rowIDs.contains(pinned))
    profile.list.showWaitingPins()
    #expect(shown(after: nil) == nil && !profile.list.rowIDs.contains(pinned))
  }

  /// Its author deleted the pinned post: the one behind it takes its row at once, whose change of height is declared;
  /// with none left the row goes, off screen as any deleted post.
  @Test func aDeletedPinMakesWayForTheOneBehindIt() async throws {
    let posts = [note(300), note(200)]
    let store = Store(posts + [pins(400, [posts[1].id, posts[0].id])])
    let feed = ProfileFeed(store: store, subject: .author(alice))
    let profile = open(posts)
    profile.list.setPins(try await feed.pins())
    profile.tick()
    #expect(profile.list.post(pinned)?.repostedPost?.id == posts[0].id)
    profile.list.restoredReferenceEnded(.touch)

    for (post, left) in [(posts[0], posts[1]), (posts[1], nil)] {
      let deletion = author.sign(createdAt: 500, kind: 5, tags: [["e", post.id.hex]], content: "")
      store.add([deletion])
      profile.list.setPins(try await feed.pins())
      profile.list.receive([deletion])
      profile.tick()
      #expect(profile.list.post(pinned)?.repostedPost?.id == left?.id)
      if left != nil { #expect(profile.recorder.batches.last?.heightChanges.keys.contains(pinned) == true) }
    }
    #expect(profile.list.rowIDs.contains(pinned))
    profile.hold.onScreen = false
    profile.tick()
    #expect(!profile.list.rowIDs.contains(pinned))
  }

  /// A post muted for its words is no pin; on the profile of somebody muted it is one line, like their other posts.
  @Test func aMutedPinIsLeftOutOrOneLine() async throws {
    let posts = [note(300, "loud words"), note(200)]
    let store = Store(posts + [pins(400, [posts[1].id, posts[0].id])])
    func rules(_ kind: MuteItem.Kind, _ value: String) -> MuteRules {
      MuteRules([MuteItem(kind: kind, value: value)], account: nil, at: 0, version: 1)
    }
    let words = rules(.word, "loud")
    let profile = open(posts, mutes: words)
    profile.list.setPins(try await ProfileFeed(store: store, subject: .author(alice), mutes: words).pins())
    profile.tick()
    #expect(profile.list.post(pinned)?.repostedPost?.id == posts[1].id)
    #expect(profile.list.post(pinned)?.morePins == 0)

    let person = rules(.person, alice.hex)
    let muted = open(posts, mutes: person)
    muted.list.setPins(try await ProfileFeed(store: store, subject: .author(alice), mutes: person).pins())
    muted.tick()
    #expect(muted.list.post(pinned)?.mute == .collapsed)
    muted.list.perform(.revealPost(HomeMaterializer.pinRow))
    muted.tick()
    #expect(muted.list.post(pinned)?.repostedPost?.id == posts[0].id)
    #expect(muted.list.post(pinned)?.mute == .revealed)
  }

  /// A pin muted while it shows dims, and a pull takes its row away, as it does with the post in its own place.
  @Test func aPinMutedWhileItShowsLeavesAtThePull() async throws {
    let posts = [note(300, "loud words"), note(200)]
    let feed = ProfileFeed(store: Store(posts + [pins(400, [posts[0].id])]), subject: .author(alice))
    let profile = open(posts)
    profile.list.setPins(try await feed.pins())
    profile.tick()
    profile.list.mutes.judge = { try? await feed.judge($0) }
    profile.list.setMutes(MuteRules([MuteItem(kind: .word, value: "loud")], account: nil, at: 0, version: 1))
    await profile.list.mutes.judging?.value
    profile.tick()
    #expect(profile.list.post(pinned)?.mute == .dimmed)
    profile.list.refresh()
    profile.tick()
    #expect(profile.list.rowIDs == [header] + ids([posts[1]]) + [end])
  }
}
