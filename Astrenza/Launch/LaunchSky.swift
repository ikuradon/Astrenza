import Foundation

/// Tonight's moon, worked out on the phone (Jean Meeus, "Astronomical Algorithms", chapters 47 to 49, the larger terms:
/// right to about half an hour). Nobody is asked, and no place is needed.
struct SkyMoon: Equatable {
  /// How far it is from the sun, in degrees: 0 new, 90 half and growing, 180 full.
  let angle: Double
  /// Days since the new moon.
  let age: Double
  let name: Name
  /// South of the equator its other side is lit.
  let isMirrored: Bool

  enum Name: Hashable {
    case new, firstQuarter, full, lastQuarter
    /// The nights that have a name of their own in Japanese, counted from the new moon's.
    case night(Int)
    case growing, swelling, shrinking, thin
  }

  private static let nights: Set<Int> = [3, 13, 14, 15, 16, 17, 18, 19, 20, 26]

  /// The moon of the evening that `date` belongs to: until five in the morning that is the evening before.
  init(on date: Date, in zone: TimeZone = .current) {
    let calendar = Self.calendar(in: zone)
    let evening = Self.evening(of: date, in: zone)
    let angle = Self.angle(at: evening)
    let age = evening.timeIntervalSince(Self.newMoon(before: evening)) / 86_400
    (self.angle, self.age, isMirrored) = (angle, age, Self.isSouthern(zone))
    let days = calendar.dateComponents(
      [.day], from: calendar.startOfDay(for: evening - age * 86_400), to: calendar.startOfDay(for: evening))
    let night = (days.day ?? 0) + 1
    name =
      Self.quarter(of: evening, in: calendar)
      ?? (Self.nights.contains(night)
        ? .night(night) : angle < 90 ? .growing : angle < 180 ? .swelling : angle < 270 ? .shrinking : .thin)
  }

  /// One of the four that a calendar of the moon names has its night.
  var isQuarter: Bool {
    switch name {
    case .new, .firstQuarter, .full, .lastQuarter: true
    default: false
    }
  }

  /// Days and years as everywhere, whatever calendar the phone shows.
  static func calendar(in zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }

  private static func evening(of date: Date, in zone: TimeZone) -> Date {
    let calendar = calendar(in: zone)
    let day = calendar.startOfDay(for: date - 5 * 3_600)
    return calendar.date(bySettingHour: 21, minute: 0, second: 0, of: day) ?? date
  }

  private static func angle(at date: Date) -> Double {
    let centuries = (date.timeIntervalSince1970 / 86_400 + 2_440_587.5 + 69 / 86_400 - 2_451_545) / 36_525
    func wave(_ degrees: Double) -> Double { sin(degrees * .pi / 180) }
    let distance = 297.8501921 + 445_267.1114034 * centuries
    let sun = 357.5291092 + 35_999.0502909 * centuries
    let moon = 134.9633964 + 477_198.8675055 * centuries
    let waves =
      6.289 * wave(moon) - 2.1 * wave(sun) + 1.274 * wave(2 * distance - moon) + 0.658 * wave(2 * distance)
      + 0.214 * wave(2 * moon) + 0.11 * wave(distance)
    return (distance + waves).wrapped(360)
  }

  private static let month = 29.530589

  private static func newMoon(before date: Date) -> Date {
    var moment = date - angle(at: date) / 360 * month * 86_400
    for _ in 0..<6 {
      let angle = angle(at: moment)
      moment -= (angle > 180 ? angle - 360 : angle) / 360 * month * 86_400
    }
    return moment
  }

  /// The quarter that falls on this day.
  private static func quarter(of evening: Date, in calendar: Calendar) -> Name? {
    let day = calendar.startOfDay(for: evening)
    guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
    let quarters: [(Double, Name)] = [(0, .new), (90, .firstQuarter), (180, .full), (270, .lastQuarter)]
    return quarters.first { quarter, _ in
      func off(_ date: Date) -> Double { (angle(at: date) - quarter + 180).wrapped(360) - 180 }
      return abs(off(day)) < 90 && off(day) < 0 && off(next) >= 0
    }?.1
  }

  /// By the name of the time zone, which says it well enough without asking where the phone is.
  static func isSouthern(_ zone: TimeZone) -> Bool {
    let parts = zone.identifier.split(separator: "/")
    guard let first = parts.first, let place = parts.last else { return false }
    if ["Australia", "Antarctica"].contains(first) || parts.contains("Argentina") { return true }
    return southern.contains(place)
  }

  private static let southern: Set<Substring> = [
    "Johannesburg", "Maputo", "Harare", "Lusaka", "Luanda", "Lubumbashi", "Windhoek", "Gaborone", "Maseru", "Mbabane",
    "Blantyre", "Dar_es_Salaam", "Sao_Paulo", "Buenos_Aires", "Santiago", "Punta_Arenas", "Coyhaique", "Montevideo",
    "Asuncion", "La_Paz", "Lima", "Bahia", "Recife", "Maceio", "Araguaina", "Cuiaba", "Campo_Grande", "Porto_Velho",
    "Rio_Branco", "Eirunepe", "Stanley", "South_Georgia", "St_Helena", "Mauritius", "Reunion", "Antananarivo",
    "Mayotte", "Comoro", "Chagos", "Christmas", "Cocos", "Kerguelen", "Jakarta", "Makassar", "Dili", "Auckland",
    "Chatham", "Fiji", "Tongatapu", "Apia", "Pago_Pago", "Noumea", "Port_Moresby", "Bougainville", "Guadalcanal",
    "Efate", "Tahiti", "Marquesas", "Gambier", "Rarotonga", "Niue", "Pitcairn", "Easter", "Norfolk", "Funafuti",
    "Wallis", "Fakaofo",
  ]
}

extension SkyMoon.Name {
  var words: String {
    switch self {
    case .new: String(localized: "New moon")
    case .firstQuarter: String(localized: "First quarter")
    case .full: String(localized: "Full moon")
    case .lastQuarter: String(localized: "Last quarter")
    case .night(3): String(localized: "Young crescent")
    case .night(13): String(localized: "Thirteenth-night moon")
    case .night(14): String(localized: "Almost full moon")
    case .night(15): String(localized: "Fifteenth-night moon")
    case .night(16): String(localized: "Hesitant moon")
    case .night(17): String(localized: "Stand-and-wait moon")
    case .night(18): String(localized: "Sit-and-wait moon")
    case .night(19): String(localized: "Lie-and-wait moon")
    case .night(20): String(localized: "Late-night moon")
    case .night: String(localized: "Dawn moon")
    case .growing: String(localized: "Waxing crescent")
    case .swelling: String(localized: "Waxing gibbous moon")
    case .shrinking: String(localized: "Waning gibbous moon")
    case .thin: String(localized: "Waning crescent")
    }
  }
}
