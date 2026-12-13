import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// Back after eight hours without a relaunch, in the world loop (decision 0002, "Backfill after an absence"): thirty
/// authors post on four relays while the app is in the background. On a free path the backfill loads the absence
/// newest first after the foreground's resume, up to its bound; on a metered path or in mobile data mode it fetches
/// nothing beyond the resume.
struct SyncBackfillScenarioTests {
  typealias Absence = SyncLongAbsenceScenarioTests

  /// What the world holds once it settled after the return.
  struct Return {
    /// The notes of the absence the store holds, and those it does not.
    var stored: [Event] = []
    var missing: [Event] = []
    var sync: SyncMachine
    var world: World
    /// When the app came back.
    var returned: Int64

    /// The gap rows now.
    var rows: [ClosedRange<Int64>] { sync.homeGaps(unixNow: world.unixNow).rows }
  }

  static func returnAfterEightHours(metered: Bool, mobileData: Bool = false) throws -> Return {
    var config = SyncConfig()
    config.mobileData = mobileData
    var world = Absence.world()
    world.broadcast(.foreground)
    world.startSync(Absence.setup(CoverageSnapshot(kinds: config.kinds)), config: config)
    world.syncInput(.meteredPath(metered))
    world.run(for: .seconds(120))
    var cursor = World.epoch - 30
    Absence.advance(&world, cursor: &cursor, minutes: 60, step: 1)
    world.syncInput(.background)
    world.broadcast(.background)
    world.run(for: .seconds(5))
    let left = world.unixNow
    Absence.advance(&world, cursor: &cursor, minutes: 8 * 60, step: 10)
    let returned = world.unixNow
    world.broadcast(.foreground)
    world.syncInput(.foreground)
    world.run(for: .seconds(900))

    var back = Return(sync: try #require(world.sync), world: world, returned: returned)
    for index in Absence.authors.indices {
      for note in Absence.notes(index, from: left, to: cursor) {
        if try world.store.event(id: note.id) != nil {
          back.stored.append(note)
        } else {
          back.missing.append(note)
        }
      }
    }
    return back
  }

  @Test func onAFreePathTheAbsenceLoadsNewestFirstUpToTheBound() throws {
    let resumed = try Self.returnAfterEightHours(metered: true).stored.count
    let back = try Self.returnAfterEightHours(metered: false)
    let bound = SyncConfig().backfillPosts
    let loaded = back.stored.count - resumed
    #expect(!back.missing.isEmpty, "the absence is longer than the bound")
    #expect(back.sync.backfill == nil, "the backfill ended")
    // The bound counts every event its pages brought, also the few the resume stored at the edges of its pages.
    #expect(loaded >= bound * 9 / 10, "\(loaded) notes loaded after the resume")
    #expect(
      loaded <= bound + Absence.relays.count * SyncConfig().pageLimit, "\(loaded): no more than the pages in flight")
    // Newest first: a thousand notes at two hundred an hour leave only the part more than four hours before the
    // return, every note of it inside a gap row.
    let top = back.rows.filter { $0.lowerBound < back.returned }.map(\.upperBound).max() ?? 0
    #expect(top < back.returned - 4 * 3600, "the newest gap left ends \(back.returned - top) s before the return")
    #expect(back.missing.allSatisfy { note in back.rows.contains { $0.contains(note.createdAt) } })
    let problems = try back.world.syncViolations()
    #expect(problems.isEmpty, "\(problems)")
  }

  @Test(arguments: [(metered: true, mobileData: false), (false, true)])
  func onAMeteredPathOrInMobileDataModeNothingBeyondTheResumeLoads(_ cost: (metered: Bool, mobileData: Bool)) throws {
    let back = try Self.returnAfterEightHours(metered: cost.metered, mobileData: cost.mobileData)
    #expect(back.sync.fills == 0, "no gap was asked for")
    #expect(back.sync.backfill != nil, "it waits for a free path")
    #expect(back.stored.count <= Absence.relays.count * 2 * SyncConfig().pageLimit, "only the resume's pages")
    #expect(back.missing.allSatisfy { note in back.rows.contains { $0.contains(note.createdAt) } })
  }
}
