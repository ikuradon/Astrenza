import SyncCore
import Testing

@testable import RelayPool
@testable import Sync

/// Path and lifecycle changes that come while an older one is between its two steps (the sync machine and the pool
/// hear of a pause and of a resume in opposite orders): the pool and the machine both end at the last change asked
/// for.
@Suite(.serialized, .hangCap)
struct SyncShellLifecycleTests {
  /// The network path or the app's lifecycle.
  enum Kind: CaseIterable, Sendable {
    case path
    case lifecycle

    func set(_ up: Bool, on sync: Sync) async {
      switch self {
      case .path: await sync.setNetworkPath(NetworkPathStatus(available: up, interfaces: []))
      case .lifecycle: await sync.setForeground(up)
      }
    }

    var pause: PauseReason {
      switch self {
      case .path: .networkPathDown
      case .lifecycle: .background
      }
    }

    /// Whether the pool and the machine take the path as available, or the app as in the foreground.
    func heard(by sync: Sync) async throws -> (pool: Bool, machine: Bool) {
      let machine = try #require(await sync.machine)
      return switch self {
      case .path: (await sync.pool.path.available, machine.pathAvailable)
      case .lifecycle: (await sync.pool.foreground, machine.foreground)
      }
    }
  }

  /// A resume asked for while a pause waits between its steps: the pause does not finish after it.
  @Test(arguments: Kind.allCases)
  func aResumeAskedDuringAPauseIsTheLastWord(kind: Kind) async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let ran = await Self.overtake(
      bed, first: { await kind.set(false, on: $0) }, second: { await kind.set(true, on: $0) })
    guard ran else { return }
    let heard = try await kind.heard(by: bed.sync)
    #expect(heard.pool && heard.machine, "\(heard)")
    #expect(await bed.state.paused == nil)
  }

  /// A pause asked for while a resume waits between its steps: the resume does not finish after it.
  @Test(arguments: Kind.allCases)
  func aPauseAskedDuringAResumeIsTheLastWord(kind: Kind) async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await kind.set(false, on: bed.sync)
    await bed.settle()
    let ran = await Self.overtake(
      bed, first: { await kind.set(true, on: $0) }, second: { await kind.set(false, on: $0) })
    guard ran else { return }
    // The pool takes what the path says so soon after its return for one change.
    await bed.advance(by: .seconds(3))
    let heard = try await kind.heard(by: bed.sync)
    #expect(!heard.pool && !heard.machine, "\(heard)")
    #expect(await bed.state.paused == kind.pause)
  }

  /// A resume tells the pool first, so that the paging the machine then resumes finds sessions that may connect.
  @Test(arguments: Kind.allCases)
  func aResumeTellsThePoolBeforeTheMachine(kind: Kind) async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    await kind.set(false, on: bed.sync)
    await bed.settle()
    let between = try await Self.heard(by: kind, in: bed, betweenTheStepsOf: true)
    #expect(between?.pool == true && between?.machine == false, "\(String(describing: between))")
  }

  /// A pause tells the machine first, so that the pool's reports of the sessions it closes find every range paused.
  @Test(arguments: Kind.allCases)
  func aPauseTellsTheMachineBeforeThePool(kind: Kind) async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let between = try await Self.heard(by: kind, in: bed, betweenTheStepsOf: false)
    #expect(between?.pool == true && between?.machine == false, "\(String(describing: between))")
  }

  /// What the pool and the machine had heard while the change to `up` was held between its two steps; nil when the
  /// hold failed (the issue is recorded).
  static func heard(by kind: Kind, in bed: SyncTestBed, betweenTheStepsOf up: Bool) async throws -> (
    pool: Bool, machine: Bool
  )? {
    let gate = Gate()
    await bed.sync.holdLifecycleSteps { await gate.pass() }
    let held = Task { await kind.set(up, on: bed.sync) }
    guard await spin(until: { await gate.holding > 0 }) else { return nil }
    let heard = try await kind.heard(by: bed.sync)
    await gate.release()
    await held.value
    return heard
  }

  /// Holds `first` between its two steps, asks for `second` meanwhile, then lets both end and settles. False when a
  /// wait failed (the issue is recorded).
  static func overtake(
    _ bed: SyncTestBed, first: @escaping @Sendable (Sync) async -> Void,
    second: @escaping @Sendable (Sync) async -> Void
  ) async -> Bool {
    let gate = Gate()
    await bed.sync.holdLifecycleSteps { await gate.pass() }
    let asked = await bed.sync.lifecycleChangesAsked
    let older = Task { await first(bed.sync) }
    guard await spin(until: { await gate.holding > 0 }) else { return false }
    let newer = Task { await second(bed.sync) }
    // The newer change has reached the shell; it waits for the older one, or it ran.
    guard await spin(until: { await bed.sync.lifecycleChangesAsked == asked + 2 }) else { return false }
    await gate.release()
    await older.value
    await newer.value
    await bed.settle()
    return true
  }
}
