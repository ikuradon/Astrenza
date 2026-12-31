import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// What a menu offers about a person, the same words wherever it stands: a post's menus, their profile's and the card of
/// a long press on their picture.
@MainActor
enum PersonMenu {
  /// How an entry speaks of them.
  enum Naming {
    case named(String)
    /// Their own page: the name is read at the tap, their profile may come after the menu was made.
    case this(name: @MainActor () -> String)
  }

  /// To mute them for a time or for good; of a mute that is on, to end it or to pause it, and of a paused one to go on.
  static func mutes(of person: PublicKey, as naming: Naming, writer: AccountWriter) -> [PostMenuItem] {
    let mutes = writer.mutes
    let item = MuteItem(kind: .person, value: person.hex)
    if mutes.isPaused(item) {
      return [PostMenuItem(title: naming.resume, symbol: "speaker.slash") { mutes.resume(item) }]
    }
    guard mutes.isMuted(person) else {
      return [
        PostMenuItem(
          title: naming.mute, symbol: "speaker.slash",
          children: MuteLength.allCases.map { length in
            PostMenuItem(title: length.title, symbol: length.symbol) {
              _ = try? mutes.mute(.person, item.value, for: length)
            }
          }, note: String(localized: "Only this device knows"))
      ]
    }
    return [
      PostMenuItem(title: naming.unmute, symbol: "speaker.wave.2") { mutes.unmute(person, name: naming.name) },
      PostMenuItem(title: String(localized: "Pause the mute"), symbol: "pause.circle") { mutes.pause(item) },
    ]
  }
}

@MainActor extension PersonMenu.Naming {
  fileprivate var name: String {
    switch self {
    case .named(let name): name
    case .this(let name): name()
    }
  }

  fileprivate var mute: String {
    switch self {
    case .named(let name): String(localized: "Mute @\(name)")
    case .this: String(localized: "Mute this person")
    }
  }

  fileprivate var unmute: String {
    switch self {
    case .named(let name): String(localized: "Unmute @\(name)")
    case .this: String(localized: "Unmute this person")
    }
  }

  fileprivate var resume: String {
    switch self {
    case .named(let name): String(localized: "Mute @\(name) again")
    case .this: String(localized: "Mute this person again")
    }
  }
}

extension MuteLength {
  var title: String {
    switch self {
    case .sixHours: String(localized: "For 6 hours")
    case .day: String(localized: "For 1 day")
    case .week: String(localized: "For 1 week")
    case .month: String(localized: "For 1 month")
    case .forGood: String(localized: "For good")
    }
  }

  fileprivate var symbol: String { self == .forGood ? "infinity" : "clock" }
}
