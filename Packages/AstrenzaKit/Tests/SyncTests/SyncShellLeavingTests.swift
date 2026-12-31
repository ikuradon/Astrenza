import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The app was left a moment ago: its connections stay, nothing new is asked, and what waits to be sent goes out
/// (docs/spec.md, "Relays and data").
@Suite(.serialized, .hangCap)
struct SyncShellLeavingTests {
  typealias Fix = SyncFixtures

  /// What the app did on its sockets since `start`.
  struct Work: CustomStringConvertible {
    var opened = 0
    var closed = 0
    var requests = 0

    init(_ bed: SyncTestBed, since start: Int) {
      for action in bed.transport.actions[start...] {
        switch action {
        case .open: opened += 1
        case .close: closed += 1
        case .send(_, let text): if text.hasPrefix("[\"REQ\"") { requests += 1 }
        case .ping: break
        }
      }
    }

    var description: String { "\(opened) opened, \(closed) closed, \(requests) requests" }
  }

  /// As many relays as Home and a timeline in its place may read together.
  static func sixty() async throws -> SyncTestBed {
    let bed = try SyncShellReachTests.world()
    await bed.discoverAndStart()
    _ = await bed.open(.home(of: Fix.authors[0].publicKey))
    await bed.advance(by: .seconds(60))
    return bed
  }

  static func isLive(_ bed: SyncTestBed) -> Set<RelayURL> {
    Set(bed.network.state.withLock { $0.live.values })
  }

  /// A look at another app costs no connection, whoever wrote meanwhile is there, and nothing is asked before.
  @Test func aLookAtAnotherAppOpensNoConnectionAnew() async throws {
    let bed = try await Self.sixty()
    let open = Self.isLive(bed)
    #expect(open.count >= 60, "\(open.count)")
    var start = bed.transport.actions.count
    await bed.sync.setPlace(.leaving)
    await bed.advance(by: .seconds(14))
    let away = Work(bed, since: start)
    #expect(away.opened == 0 && away.closed == 0 && away.requests == 0, "\(away)")
    #expect(await bed.state.paused == .background)
    let writer = TestSigner(label: "reach-shell-0")
    let post = writer.sign(createdAt: bed.unixNow, kind: 1, content: "written meanwhile")
    bed.network.store([post], on: SyncShellReachTests.relay(0))
    start = bed.transport.actions.count
    await bed.sync.setPlace(.front)
    await bed.settle()
    let back = Work(bed, since: start)
    #expect(back.opened == 0, "\(back)")
    #expect(back.requests >= 60, "\(back)")
    #expect(try bed.store.event(id: post.id) != nil)
    #expect(await bed.state.paused == nil)
    // For comparison, after the moment is over.
    await bed.advance(by: .seconds(60))
    let still = Self.isLive(bed)
    await bed.sync.setPlace(.leaving)
    await bed.sync.setPlace(.away)
    await bed.settle()
    #expect(Self.isLive(bed).isEmpty)
    start = bed.transport.actions.count
    await bed.sync.setPlace(.front)
    await bed.advance(by: .seconds(11))
    let late = Work(bed, since: start)
    #expect(late.opened >= still.count, "\(late)")
  }

  /// The posts of a thread go out one after the other: also those that wait when their writer puts the phone away.
  @Test func aThreadGoesOutWhileTheAppIsLeft() async throws {
    let bed = try SyncShellOutboxTests.world()
    var thread: [Event] = []
    for number in 0..<10 {
      let root = thread.first.map { [["e", $0.id.hex, "", "root"]] as [NostrKit.Tag] } ?? []
      let post = Fix.account.sign(
        createdAt: Fix.now + Int64(number), kind: 1, tags: root, content: "post \(number) of a thread")
      thread.append(post)
      try await bed.sync.publish(post)
    }
    #expect(!SyncShellOutboxTests.holds(Fix.own, thread[0], in: bed), "it was out before: this shows nothing")
    await bed.sync.setPlace(.leaving)
    await bed.advance(by: .seconds(14))
    for post in thread { #expect(SyncShellOutboxTests.holds(Fix.own, post, in: bed), "\(post.content)") }
    #expect(await bed.state.outbox.isEmpty)
    // Later nothing goes out until the app is back.
    await bed.sync.setPlace(.away)
    await bed.settle()
    #expect(Self.isLive(bed).isEmpty)
    let late = SyncShellOutboxTests.post("written by a signer that took its time")
    try await bed.sync.publish(late)
    await bed.advance(by: .seconds(5))
    #expect(!SyncShellOutboxTests.holds(Fix.own, late, in: bed))
    await bed.sync.setPlace(.front)
    await bed.settle()
    #expect(SyncShellOutboxTests.holds(Fix.own, late, in: bed))
  }
}
