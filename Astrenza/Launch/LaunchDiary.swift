import Foundation

/// What the app remembers of its starts, on this phone only: how long they took, and what the next one has to know, so
/// that it need not ask for it while it opens.
struct LaunchDiary: Equatable, Sendable {
  /// How long the last starts took, in seconds, the newest last: from the moment the app was opened to the frame in
  /// which Home's posts stood. Only those that could be measured.
  private(set) var starts: [Double] = []
  /// The quickest one there ever was.
  private(set) var best: Double?
  /// The last start's joke, if it was one: the same does not come twice in a row.
  var joke: LaunchJoke?
  /// The days, evenings and nights of the last starts in them (`LaunchDay`).
  var day = 0
  var evening = 0
  var night = 0
  /// When the app was last seen in use: when it came to the front, or was left.
  var left: Date?
  /// The icon the user chose for the app, by the name of its document.
  var icon: String?
  /// Whose planet is drawn for the joke with the user's own (`LaunchOwnPlanet`).
  var planet: String?

  /// How many starts are kept.
  static let most = 20

  mutating func add(_ seconds: Double) {
    starts = Array((starts + [seconds]).suffix(Self.most))
    best = min(best ?? seconds, seconds)
  }

  mutating func forgetStarts() { (starts, best) = ([], nil) }

  /// Of the last starts, one that was measured: with an even number of them the slower one of the two in the middle, as
  /// no number is said that is better than the app was.
  var median: Double? { starts.isEmpty ? nil : starts.sorted()[starts.count / 2] }

  static let key = "launchDiary"

  static func stored(in defaults: UserDefaults) -> LaunchDiary {
    LaunchDiary(values: defaults.dictionary(forKey: key) ?? [:])
  }

  func store(in defaults: UserDefaults) { defaults.set(values, forKey: Self.key) }

  /// Keeps no trace of an account that is not one of `accounts`, by their public keys.
  static func forgetOthers(than accounts: [String], in defaults: UserDefaults) {
    guard let planet = stored(in: defaults).planet, !accounts.contains(planet) else { return }
    change(in: defaults) { $0.planet = nil }
  }

  static func change(in defaults: UserDefaults, _ change: (inout LaunchDiary) -> Void) {
    var diary = stored(in: defaults)
    change(&diary)
    diary.store(in: defaults)
  }
}

extension LaunchDiary {
  /// As it is kept.
  init(values: [String: Any]) {
    starts = Array((values["starts"] as? [Double] ?? []).suffix(Self.most))
    best = values["best"] as? Double
    joke = (values["joke"] as? String).flatMap(LaunchJoke.init(rawValue:))
    day = values["day"] as? Int ?? 0
    evening = values["evening"] as? Int ?? 0
    night = values["night"] as? Int ?? 0
    left = values["left"] as? Date
    icon = values["icon"] as? String
    planet = values["planet"] as? String
  }

  var values: [String: Any] {
    var values: [String: Any] = ["starts": starts, "day": day, "evening": evening, "night": night]
    values["best"] = best
    values["joke"] = joke?.rawValue
    values["left"] = left
    values["icon"] = icon
    values["planet"] = planet
    return values
  }
}

/// A moment by the phone's own clock, in the calendar everywhere has, whatever calendar the phone shows.
struct LaunchDay: Equatable, Sendable {
  /// Year, month and day in one number.
  let number: Int
  let year: Int
  let isNewYear: Bool
  /// The first three days of a year.
  let isNewYearDays: Bool
  let hour: Int

  init(_ date: Date, in zone: TimeZone) {
    let parts = SkyMoon.calendar(in: zone).dateComponents([.year, .month, .day, .hour], from: date)
    let (month, day) = (parts.month ?? 0, parts.day ?? 0)
    year = parts.year ?? 0
    number = (year * 100 + month) * 100 + day
    isNewYear = month == 1 && day == 1
    isNewYearDays = month == 1 && (1...3).contains(day)
    hour = parts.hour ?? 0
  }

  var isEvening: Bool { hour >= 18 || hour < 5 }
  var isDeepNight: Bool { (1..<5).contains(hour) }
}
