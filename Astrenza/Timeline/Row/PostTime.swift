import AstrenzaDesign
import Foundation
import SwiftUI
import UIKit

/// When something was written, as a list says it now (docs/spec.md, "A post in a list"). `Text(.currentDate, format:)`
/// draws it anew at the moments named here and at no other: every second in the first minute, then every minute, every
/// hour and every day. The row around it is not evaluated for that, and nothing is drawn while the app is not on
/// screen.
struct PostTime: DiscreteFormatStyle, Hashable, Codable, Sendable {
  enum Style: Hashable, Codable, Sendable {
    /// The age for a week, then the date.
    case relative
    /// The same, and of a date in another year the year alone: for the largest letters, beside a name.
    case short
    /// The age in words, for VoiceOver.
    case spoken
    /// The time of today, else the date and the time.
    case absolute
  }

  /// Below this age it says "now": a post's time has whole seconds, and the clocks of two phones differ by more.
  static let nowSeconds: TimeInterval = 5
  static let relativeDays = 7

  let date: Date
  var style: Style
  var locale = Locale.autoupdatingCurrent
  var calendar = Calendar.autoupdatingCurrent

  init(_ createdAt: Int64, style: Style) {
    date = Date(written: createdAt)
    self.style = style
  }

  func locale(_ locale: Locale) -> PostTime {
    var copy = self
    copy.locale = locale
    return copy
  }

  func format(_ now: Date) -> String {
    let age = now.timeIntervalSince(date)
    guard style != .absolute, age < Self.seconds(days: Self.relativeDays) else { return written(now) }
    if age < Self.nowSeconds { return String(localized: "now", locale: locale) }
    let unit = Self.unit(age)
    let count = Int(age / unit.seconds)
    if style == .spoken {
      let words = RelativeDateTimeFormatter()
      words.locale = locale
      // Japanese has no shorter words for it: this one only leaves out the space between the number and its unit.
      if locale.language.languageCode == .japanese { words.unitsStyle = .abbreviated }
      return words.localizedString(from: Self.components(unit.component, -count))
    }
    return Duration.seconds(Double(count) * unit.seconds).formatted(
      .units(allowed: [unit.unit], width: .narrow, maximumUnitCount: 1).locale(locale))
  }

  func discreteInput(after input: Date) -> Date? {
    let age = input.timeIntervalSince(date)
    if style == .absolute || age >= Self.seconds(days: Self.relativeDays) { return calendarStep(after: input) }
    if age < Self.nowSeconds { return date.addingTimeInterval(Self.nowSeconds) }
    let step = Self.unit(age).seconds
    return date.addingTimeInterval(((age / step).rounded(.down) + 1) * step)
  }

  func discreteInput(before input: Date) -> Date? {
    let age = input.timeIntervalSince(date)
    let start: Date
    if style == .absolute || age >= Self.seconds(days: Self.relativeDays) {
      let day = calendarStart(of: input)
      start = style == .absolute ? day : max(day, date.addingTimeInterval(Self.seconds(days: Self.relativeDays)))
    } else if age < Self.nowSeconds {
      return nil
    } else {
      let step = Self.unit(age).seconds
      start = date.addingTimeInterval(max((age / step).rounded(.down) * step, Self.nowSeconds))
    }
    return Date(timeIntervalSinceReferenceDate: start.timeIntervalSinceReferenceDate.nextDown)
  }

  // MARK: The age

  private static func seconds(days: Int) -> TimeInterval { TimeInterval(days) * 86_400 }

  private static func components(_ unit: Calendar.Component, _ count: Int) -> DateComponents {
    var components = DateComponents()
    components.setValue(count, for: unit)
    return components
  }

  private struct Unit {
    let unit: Duration.UnitsFormatStyle.Unit
    let component: Calendar.Component
    let seconds: TimeInterval
  }

  private static func unit(_ age: TimeInterval) -> Unit {
    switch age {
    case ..<60: Unit(unit: .seconds, component: .second, seconds: 1)
    case ..<3_600: Unit(unit: .minutes, component: .minute, seconds: 60)
    case ..<86_400: Unit(unit: .hours, component: .hour, seconds: 3_600)
    default: Unit(unit: .days, component: .day, seconds: 86_400)
    }
  }

  // MARK: The date

  /// The date, without a year that is this one; for `absolute` with the time, which stands alone on the day itself.
  private func written(_ now: Date) -> String {
    var format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    let isToday = calendar.isDate(date, inSameDayAs: now)
    let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
    if style == .short, !isThisYear { return date.formatted(format.year()) }
    if style != .absolute || !isToday {
      format = format.month(.defaultDigits).day()
      if !isThisYear { format = format.year() }
    }
    if style == .absolute { format = format.hour().minute() }
    return date.formatted(format)
  }

  /// A written time changes at the midnights around its own day, else with the year.
  private func calendarStep(after input: Date) -> Date? {
    guard let end = calendar.dateInterval(of: calendarUnit(input), for: input)?.end else { return nil }
    let day = calendar.startOfDay(for: date)
    return style == .absolute && input < day ? min(end, day) : end
  }

  private func calendarStart(of input: Date) -> Date {
    let start = calendar.dateInterval(of: calendarUnit(input), for: input)?.start ?? input
    // In its own year it began to say this at the midnight after its day.
    guard style == .absolute, let day = calendar.dateInterval(of: .day, for: date), input >= day.end else {
      return start
    }
    return max(start, day.end)
  }

  private func calendarUnit(_ input: Date) -> Calendar.Component {
    style == .absolute && calendar.isDate(date, inSameDayAs: input) ? .day : .year
  }
}

extension Date {
  /// A second as its writer gave it, which can be any number: never beyond the years a calendar page can say.
  init(written second: Int64) {
    self.init(timeIntervalSince1970: TimeInterval(min(max(second, 0), 253_402_300_799)))
  }
}

/// What the rows' times share.
@MainActor
final class PostTimes {
  static let shared = PostTimes()

  /// The widest an age gets in each language, whose width every age reserves: "9m" that becomes "10m" moves nothing.
  private var widest: [Locale: String] = [:]

  func widestAge(_ locale: Locale) -> String {
    if let known = widest[locale] { return known }
    let font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    let ages = [0, 59, 59 * 60, 23 * 3_600, 6 * 86_400].map { age in
      PostTime(0, style: .relative).locale(locale).format(Date(timeIntervalSince1970: TimeInterval(age)))
    }
    let width = { (age: String) in (age as NSString).size(withAttributes: [.font: font]).width }
    let found = ages.max { width($0) < width($1) } ?? ""
    widest[locale] = found
    return found
  }
}

/// The time at the end of a row's line, on one line of a fixed height (the name line, a repost's strip): the text
/// before it truncates first, and always at the same place while the age counts on.
struct HomeRowTime: View {
  let createdAt: Int64
  var alignment = Alignment.trailing
  /// A name stands on its line and has to be read: at the largest letters the time is as short as it can be.
  var isBesideName = false
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let isShort = isBesideName && dynamicTypeSize.isAccessibilitySize
    let isAbsolute = AppPreferences.shared.absoluteTimes && !isShort
    ZStack(alignment: alignment) {
      if !isAbsolute { Text(verbatim: PostTimes.shared.widestAge(locale)).hidden() }
      Text(.currentDate, format: PostTime(createdAt, style: isAbsolute ? .absolute : isShort ? .short : .relative))
        .accessibilityLabel(Self.text(createdAt))
    }
    .font(.role(.detail).monospacedDigit())
    .foregroundStyle(.textSecondary)
    // A date of the largest text would leave no room for the name.
    .grows(to: .overlay)
    .lineLimit(1)
    .layoutPriority(1)
  }

  /// The time in words, for an accessibility value.
  static func text(_ createdAt: Int64) -> Text {
    Text(.currentDate, format: PostTime(createdAt, style: AppPreferences.shared.absoluteTimes ? .absolute : .spoken))
  }
}
