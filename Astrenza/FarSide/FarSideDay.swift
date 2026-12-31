import Foundation

/// A day to try on "The far side of the moon": the start and the planet that turns while something loads go with it.
enum FarSideDay: String, CaseIterable, Sendable {
  case newYear
  case fullMoon
  case night

  /// What turns while something loads.
  var planet: PlanetKind {
    switch self {
    case .newYear: .cake
    case .fullMoon: .hare
    case .night: .night
    }
  }

  /// When it is next, or now.
  func date(from now: Date, in zone: TimeZone) -> Date {
    let calendar = SkyMoon.calendar(in: zone)
    func next(_ parts: DateComponents) -> Date {
      calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime) ?? now
    }
    switch self {
    case .newYear: return LaunchDay(now, in: zone).isNewYear ? now : next(DateComponents(month: 1, day: 1, hour: 8))
    case .night: return next(DateComponents(hour: 3))
    case .fullMoon:
      let evening = next(DateComponents(hour: 21))
      return (0..<31).lazy.map { evening + Double($0) * 86_400 }
        .first { SkyMoon(on: $0, in: zone).name == .full } ?? evening
    }
  }

  /// The start it is known for. New Year has two: the first sunrise, and then the rice cake on the planet.
  func start(_ plays: Int, using dice: inout some RandomNumberGenerator) -> LaunchShow {
    switch self {
    case .fullMoon: return .joke(.tonight)
    case .night: return .joke(.nightcap)
    case .newYear:
      if plays.isMultiple(of: 2) { return .joke(.sunrise) }
      return .start([LaunchStart.light, .stars, .moon].randomElement(using: &dice) ?? .light)
    }
  }
}

extension FarSide {
  /// What "Play it now" shows: a start as the next one can be, by what is chosen here. `plays`: how many there were.
  func played(
    _ plays: Int, for account: String?, at now: Date = Date(), in zone: TimeZone = .current, isStill: Bool,
    using dice: inout some RandomNumberGenerator
  ) -> LaunchPlan? {
    let diary = diary
    // As quick as the last one.
    var moment = LaunchMoment(
      taste: start, diary: diary, date: now, zone: zone, elapsed: 0, account: account, isStill: isStill)
    // Nobody was away.
    moment.diary.left = nil
    if let day {
      moment.date = day.date(from: now, in: zone)
      moment.taste.show = day.start(plays, using: &dice)
      // Without them there would be no rice cake.
      if moment.taste.jokes == .never { moment.taste.jokes = .asMeant }
    }
    var plan = moment.plan(using: &dice)
    plan?.played = LaunchPlan.Played(seconds: diary.starts.last)
    return plan
  }
}
