import Testing

@testable import Astrenza

/// The growths the home replay's workload log names per batch (decision 0002, "TL-1 proof"): each kind read from its
/// own layout, none for a first page's batch, and none of any kind for a row a tap revealed, so the strict checker's
/// rule that a reveal is named as no other growth holds for what the replay logs.
struct HomeReplayBatchGrowthsTests {
  /// One batch's reading: q1 revealed on a tick that also resolved its link page, its picture's size and its note
  /// (its media frame grew), and other rows that grew one kind each.
  static let read = HomeReplayBatchGrowths(
    media: ["m1", "q1"], mediaFrames: ["m1": [40, 60], "q1": [40, 60], "w1": [40, 40]], reposts: ["r1"],
    links: ["k1", "q1"], quotes: ["c1", "q1"])

  @Test func aRevealedRowIsNamedAsNoGrowthOfItsBatch() {
    let growths = HomeReplayBatchGrowths(classifying: Self.read, revealed: ["q1"], firstPage: false)
    #expect(
      growths
        == HomeReplayBatchGrowths(
          media: ["m1"], mediaFrames: ["m1": [40, 60], "w1": [40, 40]], reposts: ["r1"], links: ["k1"],
          quotes: ["c1"], revealed: ["q1"]))
  }

  @Test func withoutARevealEveryKindKeepsItsRows() {
    let growths = HomeReplayBatchGrowths(classifying: Self.read, revealed: [], firstPage: false)
    #expect(growths == Self.read)
  }

  @Test func aFirstPagesBatchNamesNoGrowth() {
    let growths = HomeReplayBatchGrowths(classifying: Self.read, revealed: ["q1"], firstPage: true)
    #expect(growths == HomeReplayBatchGrowths(revealed: ["q1"]))
  }
}
