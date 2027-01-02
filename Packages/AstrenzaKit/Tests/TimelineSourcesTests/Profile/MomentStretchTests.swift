import SyncCore
import Testing

@testable import TimelineSources

/// What is known around a moment, and what is asked for next (docs/spec.md, "Posts around a moment").
struct MomentStretchTests {
  private static let day: Int64 = 86_400
  private static let now: Int64 = 100 * day
  private static let moment: Int64 = 50 * day

  @Test func olderPostsAreAskedForFromTheMomentDownUntilNoneIsLeft() {
    var stretch = MomentStretch(around: Self.moment)
    #expect(stretch.known == nil && stretch.older == 0...Self.moment)
    // A relay has more from there down, and of that second perhaps only some.
    stretch.olderAnswered(cut: 1_000)
    #expect(stretch.known == 1_001...Self.moment && stretch.older == 0...1_000)
    #expect(stretch.holds(1_001) && !stretch.holds(1_000) && !stretch.holds(Self.moment + 1))
    stretch.olderAnswered(cut: nil)
    #expect(stretch.older == nil && stretch.holds(0))
  }

  /// A relay tells the newest of a stretch first. Shown at once, they would stand right above the moment with what was
  /// written between missing, and nothing to say so.
  @Test func newerPostsShowOnceTheirStretchIsWhole() {
    var stretch = MomentStretch(around: Self.moment)
    let top = Self.moment + Self.day
    let whole = stretch.newer(now: Self.now)
    #expect(whole == Self.moment + 1...top)
    let isWhole = stretch.newerAnswered(cut: top - 500, now: Self.now)
    #expect(!isWhole && !stretch.holds(top) && stretch.known == nil)
    // The same is asked for again when nobody answers.
    let rest = (stretch.newer(now: Self.now), stretch.newer(now: Self.now))
    #expect(rest.0 == Self.moment + 1...top - 500 && rest.1 == rest.0)
    let isDone = stretch.newerAnswered(cut: nil, now: Self.now)
    #expect(isDone)
    #expect(stretch.holds(top) && !stretch.holds(top + 1) && !stretch.reachesNow)
  }

  @Test func whoWritesLittleIsAskedAboutInLongerStretches() {
    var stretch = MomentStretch(around: Self.moment)
    var questions = 0
    while let question = stretch.newer(now: Self.now) {
      #expect(question.lowerBound == stretch.through + 1)
      stretch.newerAnswered(cut: nil, now: Self.now)
      stretch.brought(0)
      questions += 1
    }
    #expect(questions == 4 && stretch.reachesNow)
    // From then on everything new goes on from it, and a pull asks for what came since. That is a stretch like every
    // other: while only its newest posts are there, they do not show.
    #expect(stretch.holds(Self.now + 60))
    let since = stretch.newer(now: Self.now + 60)
    #expect(since == Self.now + 1...Self.now + 60)
    stretch.newerAnswered(cut: Self.now + 30, now: Self.now + 62)
    #expect(!stretch.holds(Self.now + 50) && stretch.holds(Self.now))
    stretch.newerAnswered(cut: nil, now: Self.now + 64)
    #expect(stretch.holds(Self.now + 50))
  }

  /// A relay takes longer than a second: what was asked for up to now is not behind it again once the answer is there,
  /// or the list would ask for the seconds since, and so on for as long as it is open.
  @Test func anAnswerThatTookItsTimeStillReachesNow() {
    var stretch = MomentStretch(around: Self.now - 3_600)
    let question = stretch.newer(now: Self.now)
    #expect(question?.upperBound == Self.now)
    stretch.newerAnswered(cut: nil, now: Self.now + 5)
    #expect(stretch.reachesNow)
  }

  /// Where the relays were asked already, for Home or a profile, nobody is asked again.
  @Test func whatIsCoveredIsNotAskedForAgain() {
    var stretch = MomentStretch(around: Self.moment)
    stretch.take(covered: [0...Self.day, 49 * Self.day...51 * Self.day, 52 * Self.day...Self.now])
    #expect(stretch.known == 49 * Self.day...51 * Self.day)
    #expect(stretch.older == Self.day + 1...49 * Self.day - 1)
    let newer = stretch.newer(now: Self.now)
    #expect(newer == 51 * Self.day + 1...52 * Self.day - 1)
    stretch.newerAnswered(cut: nil, now: Self.now)
    stretch.olderAnswered(cut: nil)
    #expect(stretch.known == 0...Self.now && stretch.older == nil && stretch.reachesNow)
  }

  @Test func thePostNearestToTheMomentIsKnownOnceBothSidesAre() {
    var stretch = MomentStretch(around: Self.moment)
    #expect(stretch.mayMissOlder(within: nil) && stretch.mayMissNewer(within: nil))
    // One was written three days before it.
    let distance = 3 * Self.day
    stretch.olderAnswered(cut: Self.moment - distance - 1)
    #expect(!stretch.mayMissOlder(within: distance) && stretch.mayMissOlder(within: distance + 1))
    #expect(stretch.mayMissNewer(within: distance), "there may be one the day after the moment")
    _ = stretch.newer(now: Self.now, atLeast: Self.moment + distance)
    stretch.newerAnswered(cut: nil, now: Self.now)
    #expect(!stretch.mayMissNewer(within: distance) && stretch.mayMissNewer(within: distance + 1))
  }
}
