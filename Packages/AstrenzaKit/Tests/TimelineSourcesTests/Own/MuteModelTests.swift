import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import Synchronization
import Testing

@testable import TimelineSources

/// Mutes for a time and paused ones (docs/spec.md, "Mutes").
@MainActor @Suite(.hangCap)
struct MuteModelTests {
  private let me = TestSigner(label: "mute-model-me")
  private let alice = TestSigner(label: "mute-model-alice").publicKey
  private let source = KeptMutes()
  private let clock = Clock()

  private var person: MuteItem { MuteItem(kind: .person, value: alice.hex) }

  private func model() async -> MuteModel {
    let model = MuteModel(
      account: me.publicKey, source: source, now: { [clock] in clock.time.withLock { $0 } },
      sleep: { [clock] in try await clock.sleep($0) })
    await model.load()
    return model
  }

  /// The posts come back as after an unmute: the lists hear of new rules at the second it ends, and nobody has to pull.
  @Test func aMuteEndsWhileTheAppIsOpen() async throws {
    let mutes = await model()
    var updates = mutes.updates().makeAsyncIterator()
    #expect(try mutes.mute(.person, alice.hex, for: .day) && mutes.mute(.word, "spoiler", for: .sixHours))
    #expect(await updates.next()?.people == [alice])
    #expect(await clock.pass() == .seconds(6 * 3_600))
    #expect(await updates.next()?.people == [alice])
    #expect(mutes.items.map(\.kind) == [.person])
    #expect(await clock.pass() == .seconds(18 * 3_600))
    #expect(await updates.next()?.people == [] && mutes.items.isEmpty)
  }

  @Test func aPausedMuteIsKeptAndGoesOnAsLongAsItDid() async throws {
    let first = await model()
    #expect(try first.mute(.person, alice.hex, for: .week))
    first.pause(person)
    #expect(!first.isMuted(alice) && first.isPaused(person))
    let second = await model()
    #expect(!second.isMuted(alice) && second.ownItems == first.ownItems && second.ownItems.count == 1)
    second.resume(person)
    #expect(second.isMuted(alice) && second.items.first?.until == clock.time.withLock { $0 } + 7 * 86_400)
    // Its time does not wait for it.
    second.pause(person)
    clock.time.withLock { $0 += 7 * 86_400 }
    let third = await model()
    #expect(third.items.isEmpty)
  }

  /// "Undo": until when it was, whether it was paused and its place among the others.
  @Test func aLiftedMuteIsPutBackAsItWas() async throws {
    let mutes = await model()
    #expect(try mutes.mute(.person, alice.hex, for: .week) && mutes.mute(.word, "spoiler", for: .sixHours))
    mutes.pause(person)
    let before = mutes.items
    let lifted = try #require(mutes.unmute(alice, name: "alice"))
    #expect(mutes.items.map(\.kind) == [.word])
    mutes.putBack(lifted)
    #expect(mutes.items == before && mutes.isPaused(person))
    let word = try #require(mutes.remove(before[1]))
    #expect(mutes.remove(before[1]) == nil)
    // Muted anew, for longer: that one counts. And what has ended stays so.
    #expect(try mutes.mute(.word, "spoiler", for: .week))
    let anew = mutes.items
    mutes.putBack(word)
    #expect(mutes.items == anew)
    mutes.remove(before[1])
    clock.time.withLock { $0 += 7 * 3_600 }
    mutes.putBack(word)
    #expect(mutes.items == [before[0]])
  }

  /// The account's list is written by other apps alone: what is paused of it is known on this device only.
  @Test func whatTheListMutesIsPausedHereAndTheListStaysAsItWas() async throws {
    let list = me.sign(createdAt: 50, kind: 10_000, tags: [["p", alice.hex], ["word", "spoiler"]], content: "")
    source.stored = list
    let first = await model()
    first.pause(person)
    #expect(!first.isMuted(alice) && first.publicItems.count == 2 && first.ownItems.isEmpty)
    let second = await model()
    #expect(!second.isMuted(alice) && second.isPaused(person) && source.stored == list)
    second.resume(person)
    #expect(second.isMuted(alice) && second.items.isEmpty)
    second.unmute(alice, name: "alice")
    #expect(second.isMuted(alice) && second.notice == MuteNotice(person: alice, name: "alice"))
  }
}

/// The time, which passes when the test says so.
private final class Clock: Sendable {
  let time = Mutex<Int64>(1_000)
  private let asleep = Mutex<[UUID: (left: Duration, wakes: CheckedContinuation<Void, any Error>)]>([:])

  func sleep(_ left: Duration) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (wakes: CheckedContinuation<Void, any Error>) in
        if Task.isCancelled {
          wakes.resume(throwing: CancellationError())
        } else {
          asleep.withLock { $0[id] = (left, wakes) }
        }
      }
    } onCancel: {
      asleep.withLock { $0.removeValue(forKey: id) }?.wakes.resume(throwing: CancellationError())
    }
  }

  /// Lets the time pass that somebody sleeps for, and says how long it was.
  @MainActor func pass() async -> Duration {
    while true {
      if let (id, sleeper) = asleep.withLock({ $0.min { $0.value.left < $1.value.left } }) {
        asleep.withLock { $0[id] = nil }
        time.withLock { $0 += sleeper.left.components.seconds }
        sleeper.wakes.resume()
        return sleeper.left
      }
      await Task.yield()
    }
  }
}

@MainActor
private final class KeptMutes: MuteSource {
  private var kept: Data?
  var stored: Event?

  func items() async throws -> Data? { kept }
  func save(_ items: Data) throws { kept = items }
  func list() async throws -> Event? { stored }
  func decrypt(_ content: String) async throws -> String? { nil }
}
