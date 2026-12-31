import Foundation

/// What one start of the app shows.
struct LaunchPlan: Equatable, Sendable {
  var show: LaunchShow
  /// How an everyday start gives way; a joke has its own way.
  var opening = LaunchOpening.ripple
  /// Instead of the moon that flies to the count of unread posts, where none is shown.
  var otherOpening = LaunchOpening.ripple
  /// How long it stands at least, in seconds.
  var stands: Double
  /// How long planet and name take to come together.
  var intro: Double
  /// "Reduce Motion": one picture that comes and goes.
  var isStill = false
  /// The planet of an everyday start is New Year's rice cake (`RiceCake`).
  var hasRiceCake = false
  /// The face the planet shows first.
  var face = 0.0
  /// Which of its lines a joke says.
  var round = 0
  var date = Date()
  var zone = TimeZone.current
  var icon = AppIcon.pixelPlanet
  /// Whose planet the joke with the user's own shows.
  var account: String?
  /// It is only played, on "The far side of the moon".
  var played: Played?

  struct Played: Equatable, Sendable {
    /// How long the last measured start took, after which Home stands in this one too; nil: none was measured.
    let seconds: Double?
  }

  /// How long the one shown takes to go.
  func leaves(by opening: LaunchOpening) -> Double {
    if case .joke(let joke) = show { joke.leaves } else { opening.seconds }
  }
}

/// What a start knows when it chooses.
struct LaunchMoment {
  var taste = LaunchTaste()
  var diary = LaunchDiary()
  var date: Date
  var zone = TimeZone.current
  /// How long ago the app was opened, in seconds; nil: nobody can say, and then nothing that speaks of speed comes.
  var elapsed: Double?
  var account: String?
  var isStill = false

  /// What it is to show; nil: nothing, only the plain background until Home stands. The one place that rolls the dice.
  func plan(using dice: inout some RandomNumberGenerator) -> LaunchPlan? {
    guard taste.stands > 0 else { return nil }
    let icon = diary.icon.flatMap(AppIcon.init(rawValue:)) ?? .pixelPlanet
    var plan = LaunchPlan(
      show: .start(.light), stands: taste.stands, intro: LaunchTimes.intro(taste.stands), isStill: isStill,
      date: date, zone: zone, icon: icon, account: account)
    guard !isStill else { return plan }
    let isNewYear = LaunchDay(date, in: zone).isNewYearDays && taste.jokes != .never
    // The other icons are no planet to lay it on.
    let starts = LaunchStart.allCases.filter { !isNewYear || $0 != .icon }
    plan.show = show(one: starts, hasOwnIcon: icon != .pixelPlanet, using: &dice)
    if isNewYear, case .start(let start) = plan.show { plan.hasRiceCake = start != .icon }
    if case .joke(let joke) = plan.show { plan.stands = max(joke.seconds, taste.stands) }
    plan.face = Double(Int.random(in: 0..<TurningPlanet.faces, using: &dice))
    plan.round = Int.random(in: 0..<2, using: &dice)
    let wasAway = diary.left.map { date.timeIntervalSince($0) >= LaunchOpening.homecoming } ?? false
    plan.opening = taste.opening ?? (wasAway ? .land : Self.one(of: LaunchOpening.allCases, using: &dice, \.share))
    plan.otherOpening = Self.one(of: [.ripple, .slit], using: &dice, \.share)
    return plan
  }

  private func show(
    one starts: [LaunchStart], hasOwnIcon: Bool, using dice: inout some RandomNumberGenerator
  ) -> LaunchShow {
    if let show = taste.show, show != .joke(.own) || hasOwnPlanet { return show }
    if let joke = joke(using: &dice) { return .joke(joke) }
    return .start(Self.one(of: starts, using: &dice) { $0.share(hasOwnIcon: hasOwnIcon) })
  }

  /// One for the day or the hour first, then one of those that can come at any time.
  private func joke(using dice: inout some RandomNumberGenerator) -> LaunchJoke? {
    guard taste.jokes != .never else { return nil }
    let today = LaunchDay(date, in: zone)
    if today.isNewYear, diary.day != today.number { return .sunrise }
    if today.isDeepNight, diary.night != today.number, roll(LaunchJoke.nightcap.chance, using: &dice) {
      return .nightcap
    }
    if today.isEvening, diary.evening != evening,
      SkyMoon(on: date, in: zone).isQuarter || roll(LaunchJoke.tonight.chance, using: &dice)
    {
      return .tonight
    }
    let able = LaunchJoke.rare.filter(canCome)
    guard taste.jokes != .always else {
      return able.isEmpty ? nil : Self.one(of: able, using: &dice, \.chance)
    }
    var left = Double.random(in: 0..<1, using: &dice)
    return LaunchJoke.rare.first { joke in
      left -= joke.chance * often
      return left < 0
    }.flatMap { canCome($0) ? $0 : nil }
  }

  /// The day the evening belongs to that this night began with.
  private var evening: Int { LaunchDay(date - 5 * 3_600, in: zone).number }

  /// Not the same twice in a row; one about speed only when the app is quick, by the last start and by this one so far.
  private func canCome(_ joke: LaunchJoke) -> Bool {
    guard joke != diary.joke else { return false }
    guard joke.fast.isFinite else { return joke != .own || hasOwnPlanet }
    guard let elapsed, let last = diary.starts.last else { return false }
    return elapsed < joke.fast && last <= joke.fast
  }

  private var hasOwnPlanet: Bool { account != nil && diary.planet == account }

  /// By how much the jokes come more often than they are meant to.
  private var often: Double {
    switch taste.jokes {
    case .never: 0
    case .seldom: 0.25
    case .asMeant: 1
    case .often: 4
    case .always: .infinity
    }
  }

  private func roll(_ chance: Double, using dice: inout some RandomNumberGenerator) -> Bool {
    Double.random(in: 0..<1, using: &dice) < chance * often
  }

  private static func one<Kind>(
    of kinds: [Kind], using dice: inout some RandomNumberGenerator, _ share: (Kind) -> Double
  ) -> Kind {
    var left = Double.random(in: 0..<1, using: &dice) * kinds.reduce(0) { $0 + share($1) }
    return kinds.first {
      left -= share($0)
      return left < 0
    } ?? kinds[0]
  }

  /// What the next start has to know of this one.
  func write(_ show: LaunchShow?, to diary: inout LaunchDiary) {
    let today = LaunchDay(date, in: zone)
    diary.day = today.number
    if today.isEvening { diary.evening = evening }
    if today.isDeepNight { diary.night = today.number }
    if case .joke(let joke)? = show { diary.joke = joke } else { diary.joke = nil }
  }
}
