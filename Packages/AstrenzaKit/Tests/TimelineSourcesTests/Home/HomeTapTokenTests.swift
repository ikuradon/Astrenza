import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The source's side of the list's tap token (decision 0002, "Gap load, Anchoring": the upper-half exception). An
/// upper-half tap on a load row whose older end the list accepts carries the list's token; the fill it starts applies in
/// a tick of its own, after the rest of the tick it became ready in, and what arrives in its tick waits a tick, so a
/// stream of other changes delays it at most one tick. Its batch carries the token and the row, and nothing else. A fill
/// whose token the list ended applies with the rest of its tick, unlabelled; so does every fill without a token (a lower
/// half tap, a profile list's, a load taken over by a rebuilt list).
@MainActor
struct HomeTapTokenTests {
  typealias Fix = HomeFixtures
  typealias World = HomeScanGapRowTests.World
  static let scan = HomeTimelineSource.scanRowID
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  static func tap(_ id: TimelineRowID, _ end: HomeLoadEnd, token: Int?) -> TimelineLoadTap {
    TimelineLoadTap(
      rowID: id, end: end, rowMinY: 100, rowHeight: 52, viewportMinY: 0, viewportMaxY: 800, token: token)
  }

  /// A post newer than every row: a top insert.
  static func newest(_ second: Int64) -> Event {
    HomeScanGapRowTests.author.sign(createdAt: second, kind: 1, content: "newest \(second)")
  }

  private func inserted(_ batch: TimelineApplyBatch, _ id: TimelineRowID) -> Bool { batch.insertedIDs.contains(id) }

  // MARK: The scan row

  /// The fill of an upper-half tap's token becomes ready in the tick a top post arrives in: that tick applies the top
  /// post, the next one the fill alone, labelled with the token and the scan row. The `exceptionInMixedBatch` mutant
  /// applies both in one batch and labels it.
  @Test(arguments: [nil, HomeTimelineMutant.exceptionInMixedBatch])
  func theTokensScanFillAppliesAloneInTheTickAfterTheRest(mutant: HomeTimelineMutant?) throws {
    let world = World(span: 120, gapLower: 8_050, mutant: mutant)
    let applied = world.batches.count
    world.source.loadRowTapped(Self.tap(Self.scan, .older, token: 7))
    world.source.loadGap(Self.scan, end: .older)
    let top = Self.newest(50_000)
    world.source.receive([top])
    world.source.tick(now: 2)
    let first = try #require(world.batches.dropFirst(applied).first)
    #expect(inserted(first, HomeTimelineSource.rowID(top.id)))
    if mutant == .exceptionInMixedBatch {
      #expect(first.tapToken == 7 && first.filledGaps.contains(Self.scan), "the mutant held the fill for its tick")
      return
    }
    #expect(first.tapToken == nil)
    #expect(!first.filledGaps.contains(Self.scan), "the fill applied with the top post")
    world.source.tick(now: 3)
    let fill = try #require(world.batches.last)
    #expect(world.batches.count == applied + 2)
    #expect(fill.tapToken == 7)
    #expect(fill.tapTokenRow == Self.scan)
    #expect(fill.end(of: Self.scan) == .older)
    #expect(fill.heightChanges.isEmpty && fill.updatedIDs.subtracting([Self.scan]).isEmpty)
    let posts = Set(fill.insertedIDs.filter { HomeGap.lowerBound(of: $0) == nil })
    #expect(posts.count == HomeStoreReads.pageLimit, "the fill's batch inserts what is not its page")
    #expect(world.isInOrder())
  }

  /// A top post that arrives in the tick the fill applies in waits a tick: the fill's batch holds only the fill. The
  /// `exceptionAfterTwoTicks` mutant applies the top post with it.
  @Test(arguments: [nil, HomeTimelineMutant.exceptionAfterTwoTicks])
  func whatArrivesInTheFillsTickWaitsATick(mutant: HomeTimelineMutant?) throws {
    let world = World(span: 120, gapLower: 8_050, mutant: mutant)
    world.source.loadRowTapped(Self.tap(Self.scan, .older, token: 4))
    world.source.loadGap(Self.scan, end: .older)
    var applied = world.batches.count
    world.source.tick(now: 2)
    // The tick the fill became ready in updates the scan row's label at most.
    #expect(world.batches.dropFirst(applied).allSatisfy { $0.insertedIDs.isEmpty && $0.removedIDs.isEmpty })
    applied = world.batches.count
    let top = Self.newest(50_000)
    world.source.receive([top])
    world.source.tick(now: 3)
    let fill = try #require(world.batches.last)
    #expect(fill.tapToken == 4)
    if mutant == .exceptionAfterTwoTicks {
      #expect(inserted(fill, HomeTimelineSource.rowID(top.id)), "the mutant held the top post")
      return
    }
    #expect(!inserted(fill, HomeTimelineSource.rowID(top.id)), "the top post applied with the fill")
    world.source.tick(now: 4)
    #expect(world.batches.count == applied + 2)
    #expect(world.batches.last.map { inserted($0, HomeTimelineSource.rowID(top.id)) } == true)
    #expect(world.batches.last?.tapToken == nil)
  }

  /// The list ends the token before the fill is ready, or while it waits for its tick: the fill applies with the rest
  /// of its tick, under the usual rule, and no batch carries the token.
  @Test(arguments: [false, true])
  func aFillWhoseTokenEndedAppliesWithTheRest(whileWaiting: Bool) throws {
    let world = World(span: 120, gapLower: 8_050)
    world.source.loadRowTapped(Self.tap(Self.scan, .older, token: 9))
    world.source.loadGap(Self.scan, end: .older)
    if whileWaiting { world.source.tick(now: 2) }
    let applied = world.batches.count
    world.source.tapTokenEnded(9, reason: .touch)
    let top = Self.newest(50_000)
    world.source.receive([top])
    world.source.tick(now: 3)
    #expect(world.batches.count == applied + 1)
    let batch = try #require(world.batches.last)
    #expect(batch.filledGaps.contains(Self.scan) && inserted(batch, HomeTimelineSource.rowID(top.id)))
    #expect(batch.tapToken == nil)
  }

  /// A lower-half tap carries no token, and a token the tap does not carry for this row's older end is not live: the
  /// fill applies in the tick it is ready in, unlabelled.
  @Test func aNewerEndFillCarriesNoToken() throws {
    let world = World(span: 120, gapLower: 8_050)
    let applied = world.batches.count
    world.source.loadRowTapped(Self.tap(Self.scan, .newer, token: 3))
    world.source.loadGap(Self.scan, end: .newer)
    world.source.tick(now: 2)
    let batch = try #require(world.batches.dropFirst(applied).first)
    #expect(batch.filledGaps.contains(Self.scan) && batch.tapToken == nil)
  }

  // MARK: Gap rows

  /// The newer posts (20000 down to 19610), the middle ones (10000 down to 9610) and the older ones (1000 down to 810);
  /// a gap above the middle and one below it.
  private var page: [Event] {
    (0..<40).map { Fix.event(alice, 20_000 - 10 * Int64($0)) }
      + (0..<40).map { Fix.event(alice, 10_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 1_000 - 10 * Int64($0)) }
  }
  let upper: ClosedRange<Int64> = 10_001...19_600
  let lower: ClosedRange<Int64> = 1_001...9_600
  var upperID: TimelineRowID { HomeGap.rowID(lowerBound: upper.lowerBound) }
  var lowerID: TimelineRowID { HomeGap.rowID(lowerBound: lower.lowerBound) }

  private func gapSource(_ mutant: HomeTimelineMutant? = nil) -> (HomeTimelineSource, TokenRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = TokenRecorder()
    _ = TimelineOrderWatch(source, recordsIssues: mutant == nil)
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, _, end in recorder.loads.append((id, end)) }
    source.showGaps([lower, upper])
    source.start(page, cut: false)
    recorder.tick(source)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    recorder.hold = hold
    return (source, recorder)
  }

  /// An upper-half tap's older end, whose slice arrives over several ticks, ends in the tick a top post arrives in: that
  /// tick applies the top post, and the next one the load's posts with the tapped row's removal and the gap left in its
  /// place, alone, labelled with the token and the row. The `exceptionInMixedBatch` mutant ends it with the top post.
  @Test(arguments: [nil, HomeTimelineMutant.exceptionInMixedBatch])
  func theTokensGapFillEndsAloneInTheTickAfterTheRest(mutant: HomeTimelineMutant?) throws {
    let (source, recorder) = gapSource(mutant)
    source.loadRowTapped(Self.tap(upperID, .older, token: 2))
    source.loadGap(upperID, end: .older)
    #expect(recorder.loads.last.map { $0.0 == upperID && $0.1 == .older(span: 3_600) } == true)
    let slice = [Fix.event(bob, 13_000), Fix.event(bob, 12_000), Fix.event(bob, 11_000)]
    for event in slice {
      source.receive([event])
      recorder.tick(source)
    }
    let applied = recorder.batches.count
    let left: ClosedRange<Int64> = 13_602...19_600
    let top = Fix.event(alice, 30_000)
    source.receive([top])
    source.gapLoadEnded(upperID, failure: nil, gaps: [lower, left])
    recorder.tick(source)
    let first = try #require(recorder.batches.dropFirst(applied).first)
    #expect(inserted(first, HomeTimelineSource.rowID(top.id)))
    if mutant == .exceptionInMixedBatch {
      #expect(first.tapToken == 2 && first.removedIDs.contains(upperID), "the mutant held the fill for its tick")
      return
    }
    #expect(first.tapToken == nil && first.filledGaps.isEmpty && source.index(of: upperID) != nil)
    recorder.tick(source)
    #expect(recorder.batches.count == applied + 2)
    let fill = try #require(recorder.batches.last)
    #expect(fill.tapToken == 2 && fill.tapTokenRow == upperID)
    #expect(fill.end(of: upperID) == .older)
    #expect(fill.removedIDs == [upperID])
    let leftID = HomeGap.rowID(lowerBound: left.lowerBound)
    #expect(Set(fill.insertedIDs) == Set([leftID] + slice.map { HomeTimelineSource.rowID($0.id) }))
    #expect(fill.heightChanges.isEmpty)
  }

  /// Two fills end in one tick: the newer end of the lower gap row (no token) and the token's older end of the upper
  /// one. The one without the token applies in that tick, the token's alone in the next.
  @Test func twoFillsEndingInOneTickApplyTheTokensSecond() throws {
    let (source, recorder) = gapSource()
    source.loadGap(lowerID, end: .newer)
    source.loadRowTapped(Self.tap(upperID, .older, token: 6))
    source.loadGap(upperID, end: .older)
    source.receive([Fix.event(bob, 12_000)])
    recorder.tick(source)
    let applied = recorder.batches.count
    let newer = Fix.event(bob, 5_000)
    source.receive([newer])
    source.gapLoadEnded(lowerID, failure: nil, gaps: [upper])
    source.gapLoadEnded(upperID, failure: nil, gaps: [])
    recorder.tick(source)
    let first = try #require(recorder.batches.dropFirst(applied).first)
    #expect(first.tapToken == nil)
    #expect(first.filledGaps.contains(lowerID) && !first.filledGaps.contains(upperID))
    recorder.tick(source)
    let second = try #require(recorder.batches.last)
    #expect(recorder.batches.count == applied + 2)
    #expect(second.tapToken == 6 && second.filledGaps == [upperID])
  }

  /// A rebuilt list takes over the gap loads without their tokens: the list that held the token was replaced.
  @Test(arguments: [nil, HomeTimelineMutant.tokenSurvivesRebuild])
  func aRebuiltListTakesOverTheLoadWithoutItsToken(mutant: HomeTimelineMutant?) {
    let (source, _) = gapSource()
    source.loadRowTapped(Self.tap(upperID, .older, token: 8))
    source.loadGap(upperID, end: .older)
    #expect(source.gapEnds.loads[upper.lowerBound]?.token == 8)
    let rebuilt = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    rebuilt.takeGapLoads(from: source)
    #expect(rebuilt.gapEnds.loads[upper.lowerBound] != nil)
    if mutant == .tokenSurvivesRebuild {
      #expect(rebuilt.gapEnds.loads[upper.lowerBound]?.token == 8, "the mutant drops the token")
      return
    }
    #expect(rebuilt.gapEnds.loads[upper.lowerBound]?.token == nil)
    #expect(rebuilt.tapTokens.live == nil)
  }

  /// A profile list loads its gap row's newer end whatever the list picked: no token is live and its fill's batch
  /// carries none. The `profileFillTakesException` mutant accepts the older end and labels the fill with the token.
  @Test(arguments: [nil, HomeTimelineMutant.profileFillTakesException])
  func aProfileListTakesNoToken(mutant: HomeTimelineMutant?) throws {
    let gap: ClosedRange<Int64> = 1_001...19_600
    let id = HomeGap.rowID(lowerBound: gap.lowerBound)
    let source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies, mutant: mutant)
    let recorder = TokenRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, _, end in recorder.loads.append((id, end)) }
    source.start([Fix.event(alice, 20_000), Fix.event(alice, 500)], cut: false)
    source.showGaps([gap])
    recorder.tick(source)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.loadRowTapped(Self.tap(id, .older, token: 5))
    source.loadGap(id, end: .older)
    source.receive([Fix.event(alice, 1_500)])
    recorder.tick(source)
    source.gapLoadEnded(id, failure: nil, gaps: [])
    for _ in 0..<3 { recorder.tick(source) }
    let fills = recorder.batches.filter { $0.filledGaps.contains(id) }
    if mutant == .profileFillTakesException {
      #expect(fills.contains { $0.tapToken == 5 }, "the mutant's profile fill carries no token")
      return
    }
    #expect(recorder.loads.last.map { $0.1 == .newer } == true)
    #expect(source.tapTokens.live == nil)
    #expect(!fills.isEmpty && fills.allSatisfy { $0.tapToken == nil })
  }
}

/// The batches a source applied and the gap loads it asked for.
@MainActor
private final class TokenRecorder {
  var batches: [TimelineApplyBatch] = []
  var loads: [(TimelineRowID, GapEnd)] = []
  var hold: FakeHold?
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}
