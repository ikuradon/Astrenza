import Foundation
import NostrKit
import RelayPool
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// A gap row's load on the sync shell (UX-3): `fillGap` pages the gap and returns once that fill has ended, with how
/// its ranges stopped; `state.fillingGap` shows it, so the gap row shows its loading state while it runs.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellGapFillTests {
  typealias Fix = SyncFixtures

  /// A resume with more than a page leaves a gap.
  private static func gapped() async throws -> (SyncTestBed, ClosedRange<Int64>) {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 30)])
    await bed.discoverAndStart()
    let gap = try #require(await bed.state.gaps.first)
    return (bed, gap)
  }

  @Test func aFillReturnsOnceItHasEndedAndMarksWhatItStored() async throws {
    let (bed, gap) = try await Self.gapped()
    let stream = await bed.sync.storedEvents()
    let ended = Mutex(false)
    let fill = Task {
      let result = await bed.sync.fillGap(gap)
      ended.withLock { $0 = true }
      return result
    }
    #expect(await spin(until: { await bed.state.fillingGap }))
    await bed.sync.drain()
    #expect(!ended.withLock { $0 }, "the fill returned while it ran")
    await bed.settle()
    let result = await fill.value
    #expect(result.stops.isEmpty && result.failure == nil, "\(result)")
    #expect(await !bed.state.fillingGap)
    #expect(await bed.state.gaps.isEmpty)
    var beforeMark = 0
    for await batch in stream {
      if batch.isEmpty { break }
      beforeMark += batch.count
    }
    #expect(beforeMark > 0, "the fill's posts came after its mark, or never")
  }

  /// Held paging is no fill: without a network path the fill returns at once, failed with the pause.
  @Test func aFillWithoutAPathReturnsAtOnceWithThePause() async throws {
    let (bed, gap) = try await Self.gapped()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    let result = await bed.sync.fillGap(gap)
    #expect(result.failure == .paused(.networkPathDown), "\(result)")
    #expect(await bed.state.gaps == [gap])
  }

  /// The path going away in the middle of a fill ends it, failed with the pause.
  @Test func aFillThePathStopsReturnsWithThePause() async throws {
    let (bed, gap) = try await Self.gapped()
    let fill = Task { await bed.sync.fillGap(gap) }
    #expect(await spin(until: { await bed.state.fillingGap }))
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    await bed.settle()
    let result = await fill.value
    #expect(result.failure == .paused(.networkPathDown), "\(result)")
    #expect(await !bed.state.fillingGap)
  }

  /// A fill still waiting when the sync stops returns.
  @Test func aFillEndsWhenTheSyncStops() async throws {
    let (bed, gap) = try await Self.gapped()
    let fill = Task { await bed.sync.fillGap(gap) }
    #expect(await spin(until: { await bed.state.fillingGap }))
    await bed.sync.stop()
    _ = await fill.value
  }
}
