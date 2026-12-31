import AstrenzaCore
import FakeRelay
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Store
@testable import Sync

/// The sync shell end to end on fake relays and an in-memory GRDB store, with manual clocks (decision 0002, harness
/// rules: explicit quiescence, no wall-time waits).
@Suite(.serialized, .hangCap)
struct SyncShellTests {
  typealias Fix = SyncFixtures

  // MARK: - Discovery to plan

  @Test func discoveryFindsTheAccountAndARouteFromEverySource() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.discover()
    await bed.settle()
    let discovery = await bed.state.discovery
    #expect(discovery.phase == .finished)
    let account = try #require(discovery.account)
    #expect(account.name == "shell" && account.pictureURL == "https://example.com/avatar.png")
    #expect(account.followCount == 4 && account.ownReadRelays == [Fix.own])
    #expect(account.routeSources == [.relayList: 1, .contactList: 1, .nip05: 1, .bootstrap: 1])
    #expect(
      bed.nip05.asked.withLock { $0 } == [try SyncWorld.bobAddress()],
      "only the author without a relay list is looked up")
    let result = try #require(await bed.sync.discoveryResult)
    #expect(result.routes[Fix.authors[2].publicKey]?.relays == [Fix.relayC], "unusable NIP-05 relays are dropped")
    #expect(await bed.sync.pool.sessionKeys.isEmpty, "discovery sessions close when it finishes")
  }

  /// Discovery checks a NIP-05 address against the author whose profile names it: a document that maps the name to
  /// another key gives that author no route.
  @Test func aNIP05AddressThatNamesAnotherKeyGivesNoRoute() async throws {
    let bed = try SyncWorld.make()
    let bob = try SyncWorld.bobAddress()
    bed.nip05.answers.withLock {
      $0[bob] = NIP05Resolution(address: bob, publicKey: Fix.authors[3].publicKey, relays: [Fix.relayC.string])
    }
    await bed.sync.discover()
    await bed.settle()
    #expect(bed.nip05.asked.withLock { $0 } == [bob])
    let result = try #require(await bed.sync.discoveryResult)
    #expect(result.routes[Fix.authors[2].publicKey]?.relays.contains(Fix.relayC) != true)
    #expect(await bed.state.discovery.account?.routeSources[.nip05] == nil)
  }

  /// The account's own posts, which it does not follow, come from the relay it writes to; what the screens show of the
  /// follows stays theirs.
  @Test func theAccountsOwnPostsComeFromItsWriteRelay() async throws {
    let account = Fix.account
    let bed = try SyncWorld.make()
    let posts = Fix.notes(account, count: 2)
    bed.network.store(posts, on: Fix.own)
    await bed.discoverAndStart()
    let state = await bed.state
    #expect(state.discovery.account?.followCount == 4)
    #expect(state.discovery.account?.routeSources == [.relayList: 1, .contactList: 1, .nip05: 1, .bootstrap: 1])
    #expect(state.plan?.coveredShare == 1 && state.plan?.unrouted.isEmpty == true)
    #expect(state.relays[Fix.own]?.authors == 0, "the diagnostics count follows")
    let filter = Filter(authors: [account.publicKey], kinds: [1])
    #expect(Set(try bed.store.events(matching: filter).map(\.id)) == Set(posts.map(\.id)))
    let later = account.sign(createdAt: Fix.now, kind: 1, content: "written with another client")
    await bed.publish(later, on: Fix.own)
    #expect(try bed.store.event(id: later.id) != nil, "the stream does not read the account")
  }

  @Test func theHomeSyncPlansResumesAndStreamsEveryRelay() async throws {
    let notes = [0: Fix.notes(Fix.authors[0], count: 2), 3: Fix.notes(Fix.authors[3], count: 2)]
    let bed = try SyncWorld.make(notes: notes)
    await bed.discoverAndStart()
    let state = await bed.state
    let plan = try #require(state.plan)
    #expect(Set(plan.relays) == [Fix.own, Fix.relayA, Fix.relayB, Fix.relayC, Fix.bootA, Fix.bootB])
    #expect(plan.coveredShare == 1 && plan.unrouted.isEmpty)
    #expect(plan.routeSources == [.relayList: 1, .contactList: 1, .nip05: 1, .bootstrap: 1])
    for relay in plan.relays where relay != Fix.own {
      let diagnostics = try #require(state.relays[relay])
      #expect(diagnostics.role == .outbox && diagnostics.link == .open)
      #expect(diagnostics.liveSince != nil, "\(relay) streams")
      #expect(diagnostics.resumeResults == [.complete], "\(relay): \(diagnostics.resumeResults)")
    }
    #expect(state.relays[Fix.own]?.role == .own)
    #expect(state.gaps.isEmpty && state.authorsWithGaps == 0)
    let stored = try bed.store.events(matching: Filter(kinds: [1]))
    #expect(Set(stored.map(\.id)) == Set((notes[0] ?? []).map(\.id) + (notes[3] ?? []).map(\.id)))
    let sessions = await bed.sync.pool.sessionKeys.map(\.relay)
    #expect(Set(sessions) == Set(plan.relays))
  }

  // MARK: - Live

  @Test func aLiveNoteIsStored() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let note = Fix.authors[0].sign(createdAt: Fix.now + 5, kind: 1, content: "live")
    await bed.publish(note, on: Fix.relayA)
    #expect(try bed.store.event(id: note.id) != nil)
    #expect(await bed.state.relays[Fix.relayA]?.events == 1)
  }

  // MARK: - Resume, gaps and gap fill

  static let window = (Fix.now - 3600)...Fix.now

  @Test func aResumeWithMoreThanAPageLeavesAGapThatAFillCloses() async throws {
    let notes = Fix.notes(Fix.authors[0], count: 30)
    let bed = try SyncWorld.make(notes: [0: notes])
    await bed.discoverAndStart()
    var state = await bed.state
    let results = try #require(state.relays[Fix.relayA]?.resumeResults)
    guard case .gap(let gap) = results.first, results.count == 1 else {
      Issue.record("expected one gap result, got \(results)")
      return
    }
    #expect(state.gaps == [gap] && state.authorsWithGaps == 1)
    #expect(gap.lowerBound == Self.window.lowerBound)
    let fill = Task { await bed.sync.fillGap(gap) }
    guard await spin(until: { await bed.state.fillingGap }) else { return }
    await bed.settle()
    #expect(await fill.value.stops.isEmpty)
    state = await bed.state
    #expect(state.gaps.isEmpty, "\(state.gaps)")
    #expect(try bed.store.events(matching: Filter(authors: [Fix.authors[0].publicKey], kinds: [1])).count == 30)
  }

  // MARK: - Outage and reconnect

  /// No marker offers to load what a relay that does not open may have, but whose posts are missing is known.
  @Test func anUnreachableRelaysPeopleAreMissingUntilItReconnects() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 2)])
    bed.network.setReachable(Fix.relayA, false)
    await bed.discoverAndStart()
    var state = await bed.state
    #expect(state.relays[Fix.relayA]?.link == .waiting)
    #expect(state.gaps.isEmpty && state.authorsWithGaps == 1, "\(state.gaps)")
    #expect(Array(state.unanswered.keys) == [Fix.authors[0].publicKey])
    bed.network.setReachable(Fix.relayA, true)
    await bed.advance(by: .seconds(40))
    state = await bed.state
    #expect(state.relays[Fix.relayA]?.link == .open)
    #expect(state.relays[Fix.relayA]?.liveSince != nil)
    #expect(state.gaps.isEmpty, "\(state.gaps) \(String(describing: state.relays[Fix.relayA]))")
    #expect(state.authorsWithGaps == 0 && state.unanswered.isEmpty)
  }

  @Test func aDroppedRelayReconnectsAndStreamsAgain() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await bed.drop(Fix.relayA)
    await bed.advance(by: .seconds(40))
    #expect(await bed.state.relays[Fix.relayA]?.link == .open)
    let note = Fix.authors[0].sign(createdAt: Fix.now + 50, kind: 1, content: "after the drop")
    await bed.publish(note, on: Fix.relayA)
    #expect(try bed.store.event(id: note.id) != nil, "the stream was sent again after the reconnect")
  }

  // MARK: - Background, foreground and the network path

  @Test func backgroundPausesAndForegroundResumes() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await bed.sync.setForeground(false)
    await bed.settle()
    var state = await bed.state
    #expect(state.paused == .background)
    #expect(state.relays[Fix.relayA]?.link == .background)
    #expect(await bed.sync.machine?.ranges.isEmpty == true)
    await bed.sync.setForeground(true)
    await bed.settle()
    state = await bed.state
    #expect(state.paused == nil)
    #expect(state.relays[Fix.relayA]?.link == .open && state.relays[Fix.relayA]?.liveSince != nil)
    let note = Fix.authors[0].sign(createdAt: Fix.now + 50, kind: 1, content: "after the foreground")
    await bed.publish(note, on: Fix.relayA)
    #expect(try bed.store.event(id: note.id) != nil)
  }

  @Test func aPathDownPausesAndThePathBackResumes() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false))
    await bed.settle()
    var state = await bed.state
    #expect(state.paused == .networkPathDown && state.relays[Fix.relayA]?.link == .offline)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true))
    await bed.settle()
    state = await bed.state
    #expect(state.paused == nil && state.relays[Fix.relayA]?.link == .open)
    #expect(state.relays[Fix.relayA]?.liveSince != nil)
  }

  /// The app follows its lifecycle and network path from the start, before discovery ends: a path down and the
  /// background set before `startHome` reach the new sync machine before it starts, so nothing pages; the path back and
  /// the foreground then resume every relay.
  @Test func aPathDownAndTheBackgroundBeforeTheHomeSyncAreKept() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.discover()
    await bed.settle()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false))
    await bed.sync.setForeground(false)
    await bed.sync.startHome()
    await bed.settle()
    let machine = try #require(await bed.sync.machine)
    #expect(!machine.pathAvailable && !machine.foreground)
    #expect(machine.ranges.isEmpty, "nothing pages")
    #expect(await bed.state.paused == .networkPathDown)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true))
    await bed.sync.setForeground(true)
    await bed.settle()
    let state = await bed.state
    #expect(state.paused == nil)
    #expect(state.relays[Fix.relayA]?.resumeResults == [.complete])
    #expect(state.relays[Fix.relayA]?.liveSince != nil)
  }

  /// The production caller subscribes before it reads the snapshot, applies the snapshot, and drops buffered changes
  /// the snapshot already reflects.
  @Test func theLifecycleSourceIsSubscribedBeforeTheSnapshotIsRead() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let source = RecordingLifecycleSource(snapshot: LifecycleSnapshot(isForeground: false, after: 1))
    source.post(LifecycleChange(number: 1, isForeground: true))
    let task = await bed.sync.follow(lifecycle: source)
    await bed.settle()
    #expect(source.calls == ["subscribe", "snapshot"])
    #expect(await bed.state.paused == .background, "the stale change numbered 1 is not applied after the snapshot")
    // The follower runs on its own task: the change is applied once a state says so.
    source.post(LifecycleChange(number: 2, isForeground: true))
    for await state in await bed.sync.states() where state.paused == nil { break }
    await bed.settle()
    #expect(await bed.state.relays[Fix.relayA]?.liveSince != nil)
    task.cancel()
  }
}
