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
    await sync.setRelayPosts([old])
    await sync.setHoldQueries(true)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.source != nil }
    #expect(world.rows(model) == stored.prefix(100).map(\.createdAt))
    await eventually { await sync.heldQueryCount == 1 }
    await sync.finishQueries()
    await world.settled(model, sync, questions: 1)

    await world.loadOlder(model)
    #expect(world.rows(model) == stored.map(\.createdAt))
    #expect(await sync.postQueries.count == 1)

    await world.loadOlder(model)
    #expect(world.rows(model) == stored.map(\.createdAt) + [old.createdAt])
    let asked = await sync.postQueries
    #expect(asked.last?.until == World.ago(3 * Self.day) - 1)
    #expect(asked.allSatisfy { !$0.recordsCoverage })
  }

  /// The store holds a follow's old reply, and nobody asked the relays for the others of that time: the list does not
  /// skip to it, it asks first.
  @Test func whatTheRelaysWereNotAskedForIsNotPassedOver() async throws {
    let world = try World()
    let (old, between) = (
      World.mention(World.ago(6 * Self.day), by: world.alice, of: world.me),
      World.mention(World.ago(5 * Self.day), by: world.bob, of: world.me)
    )
    world.store.add([old])
    let (model, sync) = try await world.launch()
    await sync.setRelayPosts([between])
    let task = await world.running(model, sync)
    defer { task.cancel() }
    #expect(world.rows(model) == [])
    await world.loadOlder(model)
    #expect(world.rows(model) == [between.createdAt, old.createdAt])
  }

  /// `checked` says up to when nothing is missing, so it stays where it was when nobody answered, and the next look
  /// asks for all of it again.
  @Test func checkedStaysWhenNoRelayAnswered() async throws {
    let before = MentionMarks(seen: .above(second: 0), checked: World.ago(Self.day), floor: 0)
    let world = try World(marks: before)
    let (model, sync) = try await world.launch()
    await sync.setRelayPosts([])
    await sync.setTagEnds([World.unanswered])
    let task = await world.running(model, sync)
    defer { task.cancel() }
    #expect(world.saved == before)
    await model.refresh()
    await eventually { world.saved.checked == World.ago(0) }
    #expect(await sync.postQueries.map(\.since) == Array(repeating: World.ago(4 * Self.day), count: 2))
  }

  /// A relay that holds more than its pages: the rest is asked for in shorter pieces, without a stretch left out, and
  /// `checked` moves only once there is no rest.
  @Test(arguments: [3, 100])
  func checkedStaysUntilACutWindowIsClosed(cuts: Int) async throws {
    let before = MentionMarks(seen: .above(second: 0), checked: World.ago(Self.day), floor: 0)
    let world = try World(marks: before)
    let (model, sync) = try await world.launch()
    await sync.setRelayPosts([])
    await sync.setTagEnds(Array(repeating: World.cut, count: cuts))
    let task = await world.running(model, sync)
    defer { task.cancel() }
    let closed = cuts == 3
    await eventually { !closed || world.saved.checked != before.checked }
    #expect(world.saved.checked == (closed ? World.ago(0) : before.checked))
    guard closed else { return }
    // The whole windows, newest first, meet and cover everything since three days before the last time.
    let whole = await sync.postQueries.dropFirst(cuts)
    var top = World.ago(0)
    for query in whole {
      #expect(query.until == top)
      top = query.since - 1
    }
    #expect(top == World.ago(4 * Self.day) - 1)
  }

  /// An entry can reach a relay long after it was written. The launch and a pull look three days back, the looks
  /// between them only a little.
  @Test func anEntryThatReachesARelayLateIsFoundAtLaunchAndPull() async throws {
    let checked = MentionMarks(seen: .above(second: 0), checked: World.ago(60), floor: 0)
    let world = try World(marks: checked)
    let first = World.mention(World.ago(2 * Self.day), by: world.alice, of: world.me)
    let second = World.mention(World.ago(2 * Self.day + 9), by: world.bob, of: world.me)
    let (model, sync) = try await world.launch()
    await sync.setRelayPosts([first])
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { world.rows(model) == [first.createdAt] }

    await sync.setRelayPosts([first, second])
    world.pass(300)
    model.appBecameActive()
    await world.settled(model, sync, questions: 2)
    #expect(await sync.postQueries.last?.since == World.ago(600))
    #expect(world.rows(model) == [first.createdAt])
    await model.refresh()
    await eventually { world.rows(model) == [first.createdAt, second.createdAt] }
  }

  /// Every relay others write to, and none else: neither a follow's nor one more when some do not answer.
  @Test(arguments: [(false, 8), (true, 3)])
  func onlyTheAccountsOwnRelaysAreAsked(mobileData: Bool, count: Int) async throws {
    let world = try World()
    let (model, sync) = try await world.launch(mobileData: mobileData)
    await sync.setRelayPosts([])
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await world.loadOlder(model)
    let asked = await sync.postQueries
    #expect(asked.count > 1)
    #expect(asked.allSatisfy { $0.relays == Array(World.relays.prefix(count)) })
  }

  /// Without the network at launch the look waits for it, and is asked once.
  @Test func aLaunchWithoutARelayToAskLooksOnceThereIsOne() async throws {
    let world = try World()
    let entry = World.mention(World.ago(60), by: world.alice, of: world.me)
    let (model, sync) = try await world.launch(relays: [])
    await sync.setRelayPosts([entry])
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
    await sync.setRelayPosts([World.mention(World.ago(90), by: world.bob, of: world.me)])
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
    await eventually { world.saved.seen?.createdAt == new[1].createdAt }
    model.disappeared()
    withExtendedLifetime(placement) {}
  }

  @Test func theMarksReadBackFromTheStorePerAccount() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "mentions-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "account.sqlite").path(percentEncoded: false)
    let me = HomeFixtures.key(1)
    let entry = HomeFixtures.event(HomeFixtures.key(2), 100)
    let marks = MentionMarks(seen: TimelineCursor(entry), checked: 200, floor: 50)
    try GRDBStore(path: file).saveMentionMarks(marks, of: me)
    let reopened = try GRDBStore(path: file)
    #expect(try reopened.mentionMarks(of: me) == marks)
    #expect(try reopened.mentionMarks(of: HomeFixtures.key(3)) == nil)
  }
}
