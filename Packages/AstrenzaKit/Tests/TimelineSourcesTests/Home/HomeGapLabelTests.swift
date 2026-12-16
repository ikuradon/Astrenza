import Foundation
import Testing

@testable import TimelineSources

/// A gap row's texts (decision 0002, UX-3): the range in the reader's locale and time zone, with the date only when the
/// range does not end today or spans days, and a failed load's reason. They read the same wherever the package builds,
/// Linux included, where Foundation does not localize.
struct HomeGapLabelTests {
  static let times = Date.FormatStyle.dateTime.hour().minute()
  static let dates = Date.FormatStyle.dateTime.month().day().hour().minute()

  /// Noon of a fixed day in the current calendar, and `hours` from it.
  static func noon(_ calendar: Calendar, hours: Int = 0) throws -> Date {
    let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 12)))
    return day.addingTimeInterval(TimeInterval(hours * 3_600))
  }

  static func seconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970) }

  @Test func aRangeWithinTodayShowsItsTimesOnly() throws {
    let calendar = Calendar.current
    let from = try Self.noon(calendar)
    let to = try Self.noon(calendar, hours: 1)
    let label = HomeGap.label(Self.seconds(from)...Self.seconds(to), now: to, calendar: calendar)
    #expect(label == "Load posts from \(from.formatted(Self.times)) to \(to.formatted(Self.times))")
  }

  @Test func aRangeThatSpansDaysOrEndsBeforeTodayShowsItsDates() throws {
    let calendar = Calendar.current
    let from = try Self.noon(calendar, hours: -24)
    let to = try Self.noon(calendar)
    let spanning = HomeGap.label(Self.seconds(from)...Self.seconds(to), now: to, calendar: calendar)
    #expect(spanning == "Load posts from \(from.formatted(Self.dates)) to \(to.formatted(Self.dates))")
    let yesterday = HomeGap.label(
      Self.seconds(from)...Self.seconds(from) + 60, now: to, calendar: calendar)
    let end = from.addingTimeInterval(60)
    #expect(yesterday == "Load posts from \(from.formatted(Self.dates)) to \(end.formatted(Self.dates))")
  }

  @Test func aFailedLoadsReasonReadsAsWritten() {
    #expect(HomeGapReason.text(.noConnection) == "No connection")
    #expect(HomeGapReason.text(.incomplete) == "Could not load all of them")
    #expect(ProfileListTab.replies.title == "With replies")
  }
}
