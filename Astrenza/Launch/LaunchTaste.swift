import Foundation

/// One of the starts, everyday or not.
enum LaunchShow: Hashable, Sendable {
  case start(LaunchStart)
  case joke(LaunchJoke)

  static let all = LaunchStart.allCases.map(LaunchShow.start) + LaunchJoke.allCases.map(LaunchShow.joke)

  /// What it is called where it is written down.
  var name: String {
    switch self {
    case .start(let start): start.rawValue
    case .joke(let joke): joke.rawValue
    }
  }

  init?(name: String) {
    guard let show = Self.all.first(where: { $0.name == name }) else { return nil }
    self = show
  }
}

/// What the user may set about the start, on "The far side of the moon" (`FarSide`). It is read once, when the app
/// starts; without anything set, everything is as `LaunchShows.swift` means it.
struct LaunchTaste: Equatable, Sendable {
  /// How long a start stands, in seconds: 0 to 3; 0: there is none.
  var stands = LaunchTimes.stands
  /// Nil: by chance.
  var show: LaunchShow?
  var opening: LaunchOpening?
  /// Those, and every other small surprise of the app.
  var jokes = HowOften.asMeant

  static let key = "launchTaste"

  static func stored(in defaults: UserDefaults) -> LaunchTaste {
    LaunchTaste(values: defaults.dictionary(forKey: key) ?? [:])
  }
}

extension LaunchTaste {
  /// As they are kept. A word this version does not know is no choice.
  init(values: [String: Any]) {
    if let stands = values["stands"] as? Double { self.stands = min(max(stands, 0), LaunchTimes.longest) }
    show = (values["show"] as? String).flatMap(LaunchShow.init(name:))
    opening = (values["opening"] as? String).flatMap(LaunchOpening.init(rawValue:))
    jokes = (values["jokes"] as? String).flatMap(HowOften.init(rawValue:)) ?? .asMeant
  }

  var values: [String: Any] {
    var values: [String: Any] = ["stands": stands, "jokes": jokes.rawValue]
    values["show"] = show?.name
    values["opening"] = opening?.rawValue
    return values
  }
}
