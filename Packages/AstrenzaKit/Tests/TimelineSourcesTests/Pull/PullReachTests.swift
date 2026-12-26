import Testing
import TimelineSources

/// What a finger that pulls a list is told, and when lifting it refreshes (docs/spec.md, "A pull").
struct PullReachTests {
  @Test func theFingerIsToldOfTheThresholdEachTimeItPassesIt() {
    var reach = PullReach()
    let told = [0, 40, 83, 84, 120, 90, 60, 0, 30, 100].map { reach.pull(to: $0) }
    #expect(told == [nil, nil, nil, .threshold, nil, nil, .back, nil, nil, .threshold])
    #expect(reach.refreshes)
  }

  /// A finger that trembles at the threshold is told once, and what it was told holds.
  @Test func aTremblingFingerIsToldOnce() {
    var reach = PullReach()
    let told = [84, 82, 85, 81, 84.5, 80].map { reach.pull(to: $0) }
    #expect(told == [.threshold, nil, nil, nil, nil, nil])
    #expect(reach.refreshes)
  }
}
