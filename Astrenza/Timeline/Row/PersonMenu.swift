import HomeTimeline
import NostrKit
import RelayCore
import SwiftUI
import TimelineSources
import UIKit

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

  /// The menu under somebody's card. On the account's own picture only what does something there.
  static func card(
    of person: PressedPerson, writer: AccountWriter, open: @escaping @MainActor (PublicKey) -> Void
  ) -> [[PostMenuItem]] {
    let key = person.key
    let name = NotSentSection.line(person.profile?.unmasked.name ?? HomeKeyLabel.short(key))
    let share = PostMenuItem(title: String(localized: "Share"), symbol: "square.and.arrow.up") {
      Task { await writer.share(key) }
    }
    let posts = [profile(of: person, open)] + around(person, writer)
    guard key != writer.account else { return [posts + [share]] }
    let mutes = mutes(of: key, as: .named(name), writer: writer)
    guard writer.canWrite else { return [mutes + posts + [share]] }
    let mention = PostMenuItem(title: String(localized: "Mention"), symbol: "at") {
      writer.compose(at: .newPost, mentioning: ComposedPerson(key: key, name: person.profile?.publicName))
    }
    let list = PostMenuItem(title: String(localized: "Add to a list"), symbol: "text.badge.plus") {
      writer.lists.choosing = ListedPerson(id: key, name: name)
    }
    return [[mention] + mutes + [list] + posts + [share], [follow(ListedPerson(id: key, name: name), writer)]]
  }

  /// The menu of somebody in a list of who did something, where nothing else can be done about them.
  static func row(
    of person: PressedPerson, writer: AccountWriter?, open: @escaping @MainActor (PublicKey) -> Void
  ) -> [[PostMenuItem]] {
    [[profile(of: person, open)] + around(person, writer)]
  }

  private static func profile(
    of person: PressedPerson, _ open: @escaping @MainActor (PublicKey) -> Void
  ) -> PostMenuItem {
    PostMenuItem(title: String(localized: "Open profile"), symbol: "person.crop.circle") { open(person.key) }
  }

  /// What they wrote when they did what the row tells of, and Home.
  private static func around(_ person: PressedPerson, _ writer: AccountWriter?) -> [PostMenuItem] {
    let moment = PersonMoment(person.key, person.profile, at: person.second)
    return PostMenuItem.around(moment.map { [$0] } ?? [], writer: writer)
  }

  /// Their address, for another app or for somebody else. Copied, it is the key alone, which every field for a person
  /// takes; shared, it says where they can be found.
  static func addresses(of person: PublicKey, writer: AccountWriter) -> [PostMenuItem] {
    [
      PostMenuItem(title: String(localized: "Copy npub"), symbol: "doc.on.doc") {
        UIPasteboard.general.string = try? NIP19Entity.npub(person).bech32()
      },
      PostMenuItem(title: String(localized: "Share"), symbol: "square.and.arrow.up") {
        Task { await writer.share(person) }
      },
    ]
  }

  private static func follow(_ person: ListedPerson, _ writer: AccountWriter) -> PostMenuItem {
    guard writer.activity.follows.contains(person.id) else {
      return PostMenuItem(title: String(localized: "Follow"), symbol: "person.badge.plus") {
        Task { await writer.setFollowing(person.id, true) }
      }
    }
    // Asked about first, as on their profile.
    return PostMenuItem(title: String(localized: "Unfollow"), symbol: "person.badge.minus", isDestructive: true) {
      writer.unfollowing = person
    }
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
      PostMenuItem(title: naming.unmute, symbol: "speaker.wave.2") { writer.unmute(person, name: naming.name) },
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

extension AccountWriter {
  /// Opens the share sheet for somebody's address.
  func share(_ person: PublicKey) async {
    let relays = await relayHint(for: person).map { [$0.string] } ?? []
    guard let address = try? NostrURI.uri(for: .nprofile(ProfilePointer(pubkey: person, relays: relays))) else {
      return
    }
    sharing = SharedAddress(text: address)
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
