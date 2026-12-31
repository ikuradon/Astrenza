import Foundation

/// Every small surprise of the app (docs/spec.md, "Small surprises"), in the order in which "What was found" shows them.
/// The part of a name behind its point is the surprise's own in the list of its place.
enum AppSurprise: String, CaseIterable, Sendable {
  case light = "start.light"
  case stars = "start.stars"
  case moon = "start.moon"
  case icon = "start.icon"
  case ripple = "opening.ripple"
  case slit = "opening.slit"
  case pill = "opening.pill"
  case land = "opening.land"
  case race = "joke.race"
  case blazing = "joke.blazing"
  case over = "joke.over"
  case own = "joke.own"
  case tonight = "joke.tonight"
  case nightcap = "joke.nightcap"
  case sunrise = "joke.sunrise"
  case riceCake = "start.cake"

  case pullOrbit = "pull.orbit"
  case pullSunrise = "pull.sunrise"
  case pullCells = "pull.cells"
  case pullSling = "pull.sling"
  case pullStars = "pull.stars"

  case comet = "planet.comet"
  case night = "planet.night"
  case ring = "planet.ring"
  case hare = "planet.hare"
  case eyes = "planet.eyes"

  case heartPlanet = "moment.heart-planet"
  case heartMoon = "moment.heart-moon"
  case repostMoon = "moment.repost-moon"
  case linePlanet = "moment.line-planet"
  case moonsLand = "moment.moons-land"
  case flag = "place.flag"
  case envelope = "place.envelope"

  case fingerDrawing = "chill.drawing"
  case marshmallow = "chill.marshmallow"
  case rabbit = "chill.rabbit"

  /// Nil: one that is in no list here, such as the planet of another day.
  init?(_ show: LaunchShow) {
    switch show {
    case .start(let start): self.init(rawValue: "start.\(start.rawValue)")
    case .joke(let joke): self.init(joke)
    }
  }

  init?(_ joke: LaunchJoke) { self.init(rawValue: "joke.\(joke.rawValue)") }
  init?(_ opening: LaunchOpening) { self.init(rawValue: "opening.\(opening.rawValue)") }
  init?(pull drawing: String) { self.init(rawValue: "pull.\(drawing)") }
  init?(planet kind: String) { self.init(rawValue: "planet.\(kind)") }
  init?(_ moment: SmallMoment) { self.init(rawValue: "moment.\(moment.rawValue)") }

  /// Where in the app they are.
  enum Place: CaseIterable {
    case start, pull, loading, elsewhere, chill

    var title: LocalizedStringResource {
      switch self {
      case .start: "When the app opens"
      case .pull: "In a pull"
      case .loading: "While something loads"
      case .elsewhere: "Here and there"
      case .chill: "Chill"
      }
    }

    var surprises: ArraySlice<AppSurprise> {
      switch self {
      case .start: AppSurprise.allCases[...15]
      case .pull: AppSurprise.allCases[16...20]
      case .loading: AppSurprise.allCases[21...25]
      case .elsewhere: AppSurprise.allCases[26...32]
      case .chill: AppSurprise.allCases[33...]
      }
    }
  }
}

/// What they are called, and what is said of one that was not seen yet.
extension AppSurprise {
  var title: LocalizedStringResource { words.title }
  /// Three words and no more.
  var hint: LocalizedStringResource { words.hint }

  private typealias Words = (title: LocalizedStringResource, hint: LocalizedStringResource)
  private var words: Words {
    let name = LocalizedStringResource(stringLiteral: rawValue)
    return Self.words[self] ?? (name, name)
  }

  private static let words: [AppSurprise: Words] = [
    .light: ("A ray of light", "A bright start"),
    .stars: ("Stars in line", "Dots become letters"),
    .moon: ("The moon drops a name", "Letters fall down"),
    .icon: ("From your icon", "A familiar face"),
    .ripple: ("Ripple of the orbit", "Like a pond"),
    .slit: ("The orbit opens", "Up and down"),
    .pill: ("The moon has news", "Towards the unread"),
    .land: ("Welcome back", "After a day"),
    .race: ("Race with light", "Against the fastest"),
    .blazing: ("blazing fast™", "Something is burning"),
    .over: ("Too much momentum", "Could not stop"),
    .own: ("Your very own planet", "The other side"),
    .tonight: ("Tonight’s moon", "Once it’s dark"),
    .nightcap: ("Half asleep", "Much too late"),
    .sunrise: ("First sunrise", "Once a year"),
    .riceCake: ("With an orange on top", "Early in January"),
    .pullOrbit: ("The orbit closes", "Pull and roll"),
    .pullSunrise: ("The planet rises", "Pull at dawn"),
    .pullCells: ("Built of cells", "Pull and build"),
    .pullSling: ("Sling the moon", "Pull and release"),
    .pullStars: ("The icon’s stars", "Pull much further"),
    .comet: ("Comet", "With a tail"),
    .night: ("City lights", "After lights out"),
    .ring: ("A ring for the moon", "Round and tilting"),
    .hare: ("The hare in the moon", "Rare, with ears"),
    .eyes: ("Waiting together", "After five seconds"),
    .heartPlanet: ("A planet for a heart", "Tap a heart"),
    .heartMoon: ("Once around", "Tap another heart"),
    .repostMoon: ("Off with the post", "Repost a post"),
    .linePlanet: ("Up and down again", "Nothing is new"),
    .moonsLand: ("Three dots land", "Every relay agreed"),
    .flag: ("A flag on the horizon", "To the end"),
    .envelope: ("An envelope with a ring", "Before any message"),
    .fingerDrawing: ("A finger on the glass", "When it mists"),
    .marshmallow: ("A marshmallow", "By the fire"),
    .rabbit: ("Company on the moon", "Someone hops by"),
  ]
}
