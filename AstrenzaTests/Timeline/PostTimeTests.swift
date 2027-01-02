import Foundation
import Testing

@testable import Astrenza

/// What a list says of when a post was written, and when that changes (docs/spec.md, "A post in a list").
struct PostTimeTests {
  private static let zone = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
  /// 2026-12-25 23:40:00 in Tokyo.
  private static let written: Int64 = 1_798_209_600

  private func time(_ style: PostTime.Style, _ locale: String = "en_US") -> PostTime {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = Self.zone
    var time = PostTime(Self.written, style: style).locale(Locale(identifier: locale))
    time.calendar = calendar
    return time
  }

  private func after(_ seconds: Int) -> Date {
    Date(timeIntervalSince1970: TimeInterval(Self.written) + TimeInterval(seconds))
  }

  private static let day = 86_400

  /// The age counts seconds, then whole minutes, hours and days, and after a week it is the date.
  @Test(arguments: [
    (-30, "now", "now"), (4, "now", "now"), (5, "5s", "5秒"), (59, "59s", "59秒"), (60, "1m", "1分"),
    (3_599, "59m", "59分"), (3_600, "1h", "1時間"), (day - 1, "23h", "23時間"), (day, "1d", "1日"),
    (7 * day - 1, "6d", "6日"), (7 * day, "12/25/2026", "2026/12/25"),
  ])
  func theAgeOfAPost(seconds: Int, english: String, japanese: String) {
    #expect(time(.relative).format(after(seconds)) == english)
    #expect(time(.relative, "ja_JP").format(after(seconds)) == japanese)
  }

  @Test func voiceOverReadsTheAgeInWords() {
    #expect(time(.spoken).format(after(359)) == "5 minutes ago")
    #expect(time(.spoken, "ja_JP").format(after(359)) == "5分前")
    #expect(time(.spoken).format(after(2)) == "now")
  }

  @Test func theDateLeavesOutTheYearThatIsNow() {
    var old = PostTime(Self.written - Int64(10 * Self.day), style: .relative).locale(Locale(identifier: "ja_JP"))
    old.calendar = time(.relative).calendar
    #expect(old.format(after(0)) == "12/15")
  }

  /// Beside a name in the largest letters a whole date leaves no room for the name.
  @Test func theShortTimeOfAnotherYearIsTheYear() {
    #expect(time(.short).format(after(3 * Self.day)) == "3d")
    #expect(time(.short).format(after(7 * Self.day)) == "2026")
    #expect(time(.short, "ja_JP").format(after(7 * Self.day)) == "2026年")
  }

  @Test func theAbsoluteTimeFollowsTheLocale() {
    #expect(time(.absolute, "ja_JP").format(after(600)) == "23:40")
    #expect(time(.absolute, "ja_JP").format(after(1_200)) == "12/25 23:40")
    #expect(time(.absolute, "ja_JP").format(after(7 * Self.day)) == "2026/12/25 23:40")
    #expect(time(.absolute, "en_US").format(after(600)).hasSuffix("PM"))
  }

  /// A stranger writes any number as the time: it is a date with a year one can read, or "now".
  @Test(arguments: [Int64.min, -1, .max, .max - 1, 253_402_300_800])
  func aTimeBeyondEveryCalendarIsADateAllTheSame(second: Int64) {
    for style in [PostTime.Style.relative, .short, .spoken, .absolute] {
      var time = PostTime(second, style: style).locale(Locale(identifier: "ja_JP"))
      time.calendar = self.time(.relative).calendar
      let text = time.format(after(0))
      #expect(!text.isEmpty && text.count <= 14, "\(text)")
      #expect(time.discreteInput(after: after(0)).map { $0 > after(0) } ?? true)
    }
  }

  /// Each text holds until the moment named for the next one: a list draws no time more often than it changes, and none
  /// late.
  @Test(arguments: [(PostTime.Style.relative, 144), (.absolute, 2)])
  func aTimeIsDrawnAgainWhenItChanges(style: PostTime.Style, changes: Int) throws {
    let time = time(style, "ja_JP")
    var now = after(0)
    var steps: [Int] = []
    for _ in 0..<changes {
      let next = try #require(time.discreteInput(after: now))
      let before = Date(timeIntervalSinceReferenceDate: next.timeIntervalSinceReferenceDate.nextDown)
      #expect(time.format(before) == time.format(now) && time.format(next) != time.format(now), "\(next)")
      #expect(time.discreteInput(before: next) == before, "\(next)")
      steps.append(Int(next.timeIntervalSince(now)))
      now = next
    }
    if style == .relative {
      #expect(steps[0] == 5 && steps[1..<56].allSatisfy { $0 == 1 })
      #expect(steps[56..<115].allSatisfy { $0 == 60 } && steps[115..<138].allSatisfy { $0 == 3_600 })
      #expect(steps[138...].allSatisfy { $0 == Self.day })
    } else {
      #expect(steps[0] == 1_200)
    }
  }
}
