import Foundation

/// Everything the start of the app can show (docs/spec.md, "The start"), and here alone which of it comes how often and
/// for how long. How each looks is in `Drawings`.
///
/// The four that come every day, each followed by an opening.
enum LaunchStart: String, CaseIterable, Sendable {
  /// A ray of light passes and lights planet and name.
  case light
  /// Small stars grow into planet and letters.
  case stars
  /// The moon passes before the planet and drops the letters.
  case moon
  /// The icon the user chose for the app comes first.
  case icon

  /// Its part of the everyday starts. `hasOwnIcon`: the user chose another icon than the app came with, and sees that
  /// one every other time.
  func share(hasOwnIcon: Bool) -> Double {
    switch self {
    case .light: 5
    case .stars, .moon: 2
    case .icon: hasOwnIcon ? 9 : 1
    }
  }
}

/// How an everyday start gives way to Home.
enum LaunchOpening: String, CaseIterable, Sendable {
  /// The planet sinks, and its orbit spreads like a ripple.
  case ripple
  /// The screen opens along the orbit.
  case slit
  /// The moon flies to the count of unread posts.
  case pill
  /// The planet comes near and becomes the horizon.
  case land

  /// Its part among the others. The last one says welcome back instead (`homecoming`).
  var share: Double {
    switch self {
    case .ripple: 6
    case .slit, .pill: 2
    case .land: 0
    }
  }

  var seconds: Double {
    switch self {
    case .ripple: 0.3
    case .slit: 0.33
    case .pill: 0.34
    case .land: 0.35
    }
  }

  /// Who was away for so long is welcomed back.
  static let homecoming = TimeInterval(86_400)
}

/// A start that comes now and then, and has its own way out.
enum LaunchJoke: String, CaseIterable, Sendable {
  /// A race with light to the moon.
  case race
  /// The planet comes down as a ball of fire.
  case blazing
  /// The planet was too fast and rolls back.
  case over
  /// The planet's other side is the user's own.
  case own
  /// The moon as it is tonight.
  case tonight
  /// The planet still sleeps.
  case nightcap
  /// The first sunrise of the year.
  case sunrise

  /// How often it comes: at any start, or at the one it is for.
  var chance: Double {
    switch self {
    case .race: 1 / 30
    case .blazing: 1 / 100
    case .over: 1 / 50
    case .own: 1 / 60
    // Of the first starts of an evening; always at the moon's four quarters.
    case .tonight: 1 / 10
    // Of the first starts between one and five at night.
    case .nightcap: 1 / 3
    // The first start of the year's first day.
    case .sunrise: 1
    }
  }

  /// How long it stands at least.
  var seconds: Double {
    switch self {
    case .race: 1.3
    case .blazing: 1.4
    case .over: 1.2
    case .own, .tonight, .nightcap: 1.1
    case .sunrise: 1.5
    }
  }

  /// How long it takes to go.
  var leaves: Double {
    switch self {
    case .race, .over: 0.4
    case .blazing, .own: 0.45
    case .tonight, .sunrise: 0.42
    case .nightcap: 0.5
    }
  }

  /// It speaks of speed, and does so only when Home stood after so many seconds; for others it says nothing.
  var fast: Double {
    switch self {
    case .race: 0.7
    case .blazing, .over: 0.5
    case .own, .tonight, .nightcap, .sunrise: .infinity
    }
  }

  /// Those that can come at any start.
  static let rare: [LaunchJoke] = [.race, .blazing, .over, .own]
}

/// The other times of a start, in seconds from its first frame.
enum LaunchTimes {
  /// How long an everyday start stands; the user can set it (`LaunchTaste`).
  static let stands = 0.8
  /// When it says what it waits for.
  static let words = 1.8
  /// When it goes, whatever is missing.
  static let longest = 3.0
  /// After a tap.
  static let tapped = 0.12
  /// The still picture of "Reduce Motion".
  static let still = 0.25
  /// Something else is to be seen, or there was nothing but the plain background.
  static let fade = 0.2

  /// How long planet and name take to come together.
  static func intro(_ stands: Double) -> Double { min(max(stands, 0.1) * 0.74, 0.85) }
}
