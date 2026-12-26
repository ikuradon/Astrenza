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

/// What the user may set about the start. It is read once, when the app starts; without anything set, everything is as
/// `LaunchShows.swift` means it.
struct LaunchTaste: Equatable, Sendable {
  enum Jokes: String, CaseIterable, Sendable {
    case never
    case seldom
    case asMeant
    case often
    case always
  }

  /// How long a start stands, in seconds: 0 to 3; 0: there is none.
  var stands = LaunchTimes.stands
  /// Nil: by chance.
  var show: LaunchShow?
  var opening: LaunchOpening?
  var jokes = Jokes.asMeant

  private static let key = "launchTaste"

  static func stored(in defaults: UserDefaults) -> LaunchTaste {
    let values = defaults.dictionary(forKey: key) ?? [:]
    var taste = LaunchTaste()
    if let stands = values["stands"] as? Double { taste.stands = min(max(stands, 0), LaunchTimes.longest) }
    taste.show = (values["show"] as? String).flatMap(LaunchShow.init(name:))
    taste.opening = (values["opening"] as? String).flatMap(LaunchOpening.init(rawValue:))
    taste.jokes = (values["jokes"] as? String).flatMap(Jokes.init(rawValue:)) ?? .asMeant
    return taste
  }

  func store(in defaults: UserDefaults) {
    var values: [String: Any] = ["stands": stands, "jokes": jokes.rawValue]
    values["show"] = show?.name
    values["opening"] = opening?.rawValue
    defaults.set(values, forKey: Self.key)
  }
}
