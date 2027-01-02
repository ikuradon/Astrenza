import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import Sync
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// What Mentions asks for, shows and counts (docs/spec.md, "Mentions").
@MainActor @Suite(.hangCap)
struct MentionsTimelineModelTests {
  typealias World = MentionsHarness
  static let day = World.day

  /// What the store holds shows before any relay answers; then the next stored page, and only below it the relays'.
  @Test func storedEntriesShowAtOnceAndOlderOnesComeFromTheStoreThenTheRelays() async throws {
    let world = try World()
    let stored = (1...120).map { World.mention(World.ago($0 * 60), by: world.alice, of: world.me) }
    let old = World.mention(World.ago(8 * Self.day), by: world.bob, of: world.me)
    world.store.add(stored)
    let (model, sync) = try await world.launch()
    await World.holds([old], sync)
    await sync.setHoldQueries(true)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.source != nil }
    #expect(world.rows(model) == stored.prefix(100).map(\.createdAt))
    #expect(model.source?.opensAtNewest == true)
    await eventually { await sync.heldQueryCount == 1 }
    await sync.finishQueries()
    await world.settled(model, sync, questions: 1)

    await world.loadOlder(model)
    #expect(world.rows(model) == stored.map(\.createdAt))
    #expect(model.source?.opensAtNewest == false, "the list goes on following after the first look")
    #expect(await sync.postQueries.count == 1)

    await world.loadOlder(model)
    #expect(world.rows(model) == stored.map(\.createdAt) + [old.createdAt])
    #expect(await sync.postQueries[1].until == World.ago(3 * Self.day) - 1)
  }

  /// The store holds a follow's old reply, and nobody asked the relays for the others of that time: the list does not
  /// skip to it, it asks first. When no relay answers, it shows, and the end row says so.
  @Test(arguments: [false, true])
  func whatTheRelaysWereNotAskedForIsNotPassedOver(isDown: Bool) async throws {
    let world = try World()
    let (old, between) = (
      World.mention(World.ago(6 * Self.day), by: world.alice, of: world.me),
      World.mention(World.ago(5 * Self.day), by: world.bob, of: world.me)
    )
    world.store.add([old])
    let (model, sync) = try await world.launch()
    await World.holds([between], sync)
    let task = await world.running(model, sync)
    defer { task.cancel() }
    #expect(world.rows(model) == [])
    if isDown { await sync.setInbox(World.relays[0]) { $0.isDown = true } }
    await world.loadOlder(model)
    #expect(world.rows(model) == (isDown ? [old.createdAt] : [between.createdAt, old.createdAt]))
    if isDown { #expect(model.source?.profile?.end == .failed("No relay answered")) }
  }

  /// One relay's answer says nothing about the others: what only the one that was down holds comes once it is back,
  /// however long that took.
  @Test func aRelayThatWasDownIsAskedLaterForWhatItHolds() async throws {
    let world = try World()
    let relays = Array(World.relays.prefix(2))
    let (here, there) = (
      World.mention(World.ago(60), by: world.alice, of: world.me),
      World.mention(World.ago(90), by: world.bob, of: world.me)
    )
    let (model, sync) = try await world.launch(relays: relays)
    await World.holds([here], sync, on: relays[0])
    await World.holds([there], sync, on: relays[1])
    await sync.setInbox(relays[1]) { $0.isDown = true }
    let task = await world.running(model, sync, questions: 2)
    defer { task.cancel() }
    await eventually { world.rows(model) == [here.createdAt] }
    world.pass(20 * Self.day)
    model.appBecameActive()
    await world.settled(model, sync, questions: 4)
    await sync.setInbox(relays[1]) { $0.isDown = false }
    model.appBecameActive()
    await eventually { world.rows(model) == [here.createdAt, there.createdAt] }
  }

  /// A relay that does not answer holds nothing back for long.
  @Test func aPullEndsWithoutTheSlowRelay() async throws {
    let world = try World()
    let relays = Array(World.relays.prefix(2))
    let (model, sync) = try await world.launch(relays: relays)
    let new = World.mention(World.ago(-20), by: world.alice, of: world.me)
    let late = World.mention(World.ago(-10), by: world.bob, of: world.me)
    let task = await world.running(model, sync, questions: 2)
    defer { task.cancel() }
    await World.holds([new], sync, on: relays[0])
    await sync.setInbox(relays[1]) { ($0.posts, $0.isSlow) = ([late], true) }
    world.pass(30)
    await world.pull(model)
    #expect(world.rows(model) == [new.createdAt])
    #expect(model.source?.pulls?.said == nil, "the new row says it")
    await eventually { await sync.heldQueryCount == 1 }
    await sync.finishQueries()
    await eventually { world.rows(model) == [new.createdAt, late.createdAt] }
  }

  /// After a long absence there is more than one look asks for: the next goes on where it stopped, and nothing is left
  /// out.
  @Test func aLongAbsenceIsReadInFull() async throws {
    let world = try World(marks: MentionMarks(seen: .above(second: World.ago(30 * Self.day))))
    let missed = (1...300).map { World.mention(World.ago($0 * 7_200), by: world.alice, of: world.me) }
    let (model, sync) = try await world.launch()
    await sync.setInbox(World.relays[0]) { ($0.posts, $0.limit) = (missed, 20) }
    let task = await world.running(model, sync, questions: 12)
    defer { task.cancel() }
    #expect(await sync.postQueries.count == 12)
    #expect(model.badge == "99+")
    world.pass(60)
    model.appBecameActive()
    await eventually {
      Set((try? world.store.events(matching: Filter(kinds: [1])))?.map(\.id) ?? []) == Set(missed.map(\.id))
    }
  }

  /// On mobile data three relays are asked. Back on Wi-Fi the others are, for all the time they were not.
  @Test func theRelaysLeftOutOnMobileDataAreAskedOnWiFi() async throws {
    let world = try World()
    let entry = World.mention(World.ago(60), by: world.alice, of: world.me)
    let (model, sync) = try await world.launch(relays: World.relays)
    let task = await world.running(model, sync, questions: 8)
    defer { task.cancel() }
    await sync.publish { $0.mobileData = true }
    await sync.statesSettled()
    await World.holds([entry], sync, on: World.relays[5])
    world.pass(10 * Self.day)
    model.appBecameActive()
    await world.settled(model, sync, questions: 11)
    #expect(world.rows(model) == [])
    await sync.publish { $0.mobileData = false }
    await eventually { world.rows(model) == [entry.createdAt] }
  }

  /// An entry can reach a relay long after it was written. The launch and a pull look three days back, the looks
  /// between them only a little.
  @Test func anEntryThatReachesARelayLateIsFoundAtLaunchAndPull() async throws {
    let world = try World()
    let first = World.mention(World.ago(2 * Self.day), by: world.alice, of: world.me)
    let second = World.mention(World.ago(2 * Self.day + 9), by: world.bob, of: world.me)
    let (model, sync) = try await world.launch()
    let covered = World.ago(9 * Self.day)...World.ago(60)
    await sync.setInbox(World.relays[0]) { ($0.posts, $0.covered) = ([first], [covered]) }
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { world.rows(model) == [first.createdAt] }

    await World.holds([first, second], sync)
    world.pass(300)
    model.appBecameActive()
    await world.settled(model, sync, questions: 2)
    #expect(await sync.postQueries.last?.since == World.ago(600) + 1)
    #expect(world.rows(model) == [first.createdAt])
    await world.pull(model)
    await eventually { world.rows(model) == [first.createdAt, second.createdAt] }
  }

  /// Every relay others write to, and none else: neither a follow's nor one more when some do not answer.
  @Test(arguments: [(false, 8), (true, 3)])
  func onlyTheAccountsOwnRelaysAreAsked(mobileData: Bool, count: Int) async throws {
    let world = try World()
    let (model, sync) = try await world.launch(relays: World.relays, mobileData: mobileData)
    let task = await world.running(model, sync, questions: count)
    defer { task.cancel() }
    await sync.setInbox(World.relays[0]) { $0.isDown = true }
    await world.loadOlder(model)
    let asked = await sync.postQueries.map(\.relays)
    #expect(asked.count > count)
    #expect(Set(asked) == Set(World.relays.prefix(count).map { [$0] }))
  }

  /// Without the network at launch the look waits for it, and is asked once.
  @Test func aLaunchWithoutARelayToAskLooksOnceThereIsOne() async throws {
    let world = try World()
    let entry = World.mention(World.ago(60), by: world.alice, of: world.me)
    let (model, sync) = try await world.launch(relays: [])
    await World.holds([entry], sync)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.source != nil }
    await sync.statesSettled()
    #expect(await sync.postQueries.isEmpty)
    var found = DiscoveryResult(account: world.me.publicKey)
    found.ownReadRelays = [World.relays[0]]
    let summary = AccountSummary(found)
    for change in 0..<3 {
      await sync.publish {
        $0.discovery.account = summary
        $0.mobileData = change == 1
      }
      await sync.statesSettled()
    }
    await eventually { world.rows(model) == [entry.createdAt] }
    await world.settled(model, sync, questions: 1)
    #expect(await sync.postQueries.count == 1)
  }

  /// The badge starts at nothing whatever the store and the relays hold, counts what comes from then on without the
  /// muted people's, and is cleared when the tab shows the newest entry; a relaunch goes on from there.
  @Test func theBadgeCountsNewEntriesUntilTheNewestShows() async throws {
    let world = try World()
    world.store.add([World.mention(World.ago(60), by: world.alice, of: world.me)])
    let (model, sync) = try await world.launch()
    await World.holds([World.mention(World.ago(90), by: world.bob, of: world.me)], sync)
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { world.rows(model).count == 2 }
    #expect(model.badge == nil)

    world.pass(100)
    let new = [world.bob, world.alice].enumerated().map {
      World.mention(World.ago(-50 - Int64($0.offset)), by: $0.element, of: world.me)
    }
    world.store.add(new)
    await sync.store(new)
    await eventually { model.badge == "2" }
    await world.session.mutes.load()
    try world.session.mutes.mute(.person, world.bob.publicKey.hex, for: .forGood)
    model.setMutes(world.session.mutes.rules)
    await eventually { model.badge == "1" }

    // The list has the entries while its tab is hidden, and nobody has seen them.
    let placement = TopInView()
    model.source?.rowPlacement = placement
    _ = world.rows(model)
    #expect(model.newCount == 1)
    model.appeared()
    model.source?.jumpToNewest()
    await eventually {
      _ = world.rows(model)
      return model.badge == nil
    }
    await eventually { world.saved.seen?.all.createdAt == new[1].createdAt }
    model.disappeared()
    withExtendedLifetime(placement) {}
  }

  /// At a launch a follow's reply is there first, and the relays bring the older ones of others: whoever opens the tab
  /// for a moment has not seen those, however long the relays take.
  @Test func whatTheFirstLookBringsIsNewThoughANewerEntryWasSeen() async throws {
    let world = try World(marks: MentionMarks(seen: .above(second: World.ago(Self.day))))
    world.backend.pullWait = { #expect($0 != PullRule.Times.first, "a look nobody pulled for gives up") }
    world.store.add([World.mention(World.ago(60), by: world.alice, of: world.me)])
    let (model, sync) = try await world.launch()
    await World.holds([World.mention(World.ago(3_600), by: world.bob, of: world.me)], sync)
    await sync.setHoldQueries(true)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.badge == "1" }
    let placement = TopInView()
    model.source?.rowPlacement = placement
    model.appeared()
    _ = world.rows(model)
    model.disappeared()
    await sync.finishQueries()
    await eventually { model.badge == "2" }
    withExtendedLifetime(placement) {}
  }

  @Test func theMarksReadBackFromTheStorePerAccount() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "mentions-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "account.sqlite").path(percentEncoded: false)
    let me = HomeFixtures.key(1)
    let (entry, reply) = (HomeFixtures.event(HomeFixtures.key(2), 100), HomeFixtures.event(HomeFixtures.key(2), 200))
    let marks = MentionMarks(
      seen: MentionsSeen(TimelineCursor(entry), further: [1: TimelineCursor(reply)]),
      choice: MentionsChoice(shown: .written, grouping: .byPost))
    try GRDBStore(path: file).saveMentionMarks(marks, of: me)
    let reopened = try GRDBStore(path: file)
    #expect(try reopened.mentionMarks(of: me) == marks)
    #expect(try reopened.mentionMarks(of: HomeFixtures.key(3)) == nil)
  }
}
