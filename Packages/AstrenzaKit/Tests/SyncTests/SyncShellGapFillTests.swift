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
    guard await spin(until: { await bed.state.fillingGap }) else { return }
    await bed.sync.drain()
    #expect(!ended.withLock { $0 }, "the fill returned while it ran")
    await bed.settle()
    let result = await fill.value
    #expect(result.stops.isEmpty && result.failure == nil, "\(result)")
    #expect(result.asked == gap, "the newer end asks the whole gap")
    #expect(!result.cut)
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
    #expect(result.asked == nil, "held paging asks nothing")
    #expect(await bed.state.gaps == [gap])
  }

  /// The path going away in the middle of a fill ends it, failed with the pause, not with the relay the path took away.
  /// The pool's reports of the sessions it closes may reach the shell at any time after the pool heard of the path; the
  /// test delivers them all before the shell's next step, so only the order the shell keeps decides the result.
  @Test func aFillThePathStopsReturnsWithThePause() async throws {
    let (bed, gap) = try await Self.gapped()
    await bed.sync.holdLifecycleSteps { await bed.settle() }
    let fill = Task { await bed.sync.fillGap(gap) }
    guard await spin(until: { await bed.state.fillingGap }) else { return }
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    await bed.settle()
    let result = await fill.value
    #expect(result.failure == .paused(.networkPathDown), "\(result)")
    #expect(await !bed.state.fillingGap)
  }

  /// The same for the app going to the background in the middle of a fill.
  @Test func aFillTheBackgroundStopsReturnsWithThePause() async throws {
    let (bed, gap) = try await Self.gapped()
    await bed.sync.holdLifecycleSteps { await bed.settle() }
    let fill = Task { await bed.sync.fillGap(gap) }
    guard await spin(until: { await bed.state.fillingGap }) else { return }
    await bed.sync.setForeground(false)
    await bed.settle()
    let result = await fill.value
    #expect(result.failure == .paused(.background), "\(result)")
    #expect(await !bed.state.fillingGap)
  }

  /// Two gap rows loading at once: the fill of author 0's gap on relay A completes while the
  /// other fill waits for relay B, which went away. The first returns at once with no stop, and the second returns
  /// later with its own stop only.
  @Test func twoFillsAtOnceEachWaitForAndReportOnlyTheirOwnRanges() async throws {
    let bed = try SyncWorld.make(notes: [
      0: Fix.notes(Fix.authors[0], count: 30),
      1: Fix.notes(Fix.authors[1], count: 30, newest: Fix.now - 1_500),
    ])
    await bed.discoverAndStart()
    let report = try #require(await bed.sync.machine?.homeGaps(unixNow: bed.unixNow))
    let onA = try #require(report.missing[Fix.authors[0].publicKey]?.last)
    let onB = try #require(report.missing[Fix.authors[1].publicKey]?.last)
    #expect(onB.upperBound < onA.upperBound)
    // Only author 0 misses this part (relay A); both miss the older part, where relay B is gone.
    let onlyA = (onB.upperBound + 1)...onA.upperBound
    let both = onA.lowerBound...onB.upperBound
    bed.network.setReachable(Fix.relayB, false)
    await bed.drop(Fix.relayB)
    let first = Mutex<GapFillResult?>(nil)
    let stalled = Task { await bed.sync.fillGap(both) }
    guard await spin(until: { await bed.state.fillingGap }) else { return }
    let fills = await bed.sync.gapFillsAsked
    let quick = Task {
      let result = await bed.sync.fillGap(onlyA)
      first.withLock { $0 = result }
    }
    // The second fill reaches the shell before the relays are settled, or its pages would wait for the next settle.
    guard await spin(until: { await bed.sync.gapFillsAsked > fills }) else { return }
    await bed.settle()
    guard await spin(until: { first.withLock { $0 } != nil }, "the fill on relay A waited for relay B") else { return }
    #expect(await bed.state.fillingGap, "relay B's fill still runs")
    let result = try #require(first.withLock { $0 })
    #expect(result.stops.isEmpty && result.failure == nil, "\(result)")
    await quick.value
    await bed.advance(by: .seconds(130))
    await bed.settle()
    let late = await stalled.value
    #expect(late.failure != nil, "\(late)")
  }

  /// A fill still waiting when the sync stops returns.
  @Test func aFillEndsWhenTheSyncStops() async throws {
    let (bed, gap) = try await Self.gapped()
    let fill = Task { await bed.sync.fillGap(gap) }
    guard await spin(until: { await bed.state.fillingGap }) else { return }
    await bed.sync.stop()
    _ = await fill.value
  }
}
