import Foundation
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// Somebody, and when they did what a row tells of: where the posts around a moment are opened from (docs/spec.md,
/// "Posts around a moment").
struct PersonMoment: Hashable {
  let person: PublicKey
  /// As the row calls them, which may be a planet's name: it only says whose posts open.
  let name: String
  let second: Int64

  /// Nil for a time nobody can know: it was not told, or a relay says it is still to come.
  init?(
    _ person: PublicKey, _ profile: HomeProfile?, at second: Int64?,
    now: Int64 = Int64(Date().timeIntervalSince1970)
  ) {
    guard let second, second > 0, second <= now else { return nil }
    self.person = person
    self.second = second
    name = NotSentSection.line(profile?.name ?? HomeKeyLabel.short(person))
  }
}

extension HomePost {
  /// Who reposted what this row draws, and when. A pinned post is drawn the same way, but nobody did anything then.
  var repostMoment: PersonMoment? {
    guard case .repost = body, morePins == nil else { return nil }
    return PersonMoment(author, profile, at: createdAt)
  }

  /// The people a row of Mentions tells of, the newest first, each at their newest.
  var activityMoments: [PersonMoment] {
    guard activity != nil else { return [] }
    var known: Set<PublicKey> = []
    return people.filter { known.insert($0.author).inserted }
      .compactMap { PersonMoment($0.author, $0.profile, at: $0.createdAt) }
  }
}

extension EnvironmentValues {
  /// Of the repost a post is drawn in, for the menus under it.
  @Entry var repostMoment: PersonMoment?
}

/// What opens lists around a moment (`AccountTabsModel`).
struct AroundRoutes {
  let posts: @MainActor (PersonMoment) -> Void
  /// Nil for a second at which Home cannot be shown.
  let home: @MainActor (Int64) -> (@MainActor () -> Void)?
}

extension PostMenuItem {
  /// "Posts by NAME around this time", with the names below it when they are several, and Home at the time of the first;
  /// nothing where no list opens.
  @MainActor static func around(_ moments: [PersonMoment], writer: AccountWriter?) -> [PostMenuItem] {
    guard let first = moments.first, let routes = writer?.around else { return [] }
    let symbol = "clock.arrow.circlepath"
    let posts =
      if moments.count == 1 {
        PostMenuItem(title: String(localized: "Posts by \(first.name) around this time"), symbol: symbol) {
          routes.posts(first)
        }
      } else {
        PostMenuItem(
          title: String(localized: "Posts around this time"), symbol: symbol,
          children: moments.map { moment in
            PostMenuItem(title: moment.name, symbol: "person.crop.circle") { routes.posts(moment) }
          })
      }
    let home = routes.home(first.second).map { open in
      PostMenuItem(title: String(localized: "Home around this time"), symbol: "house", perform: open)
    }
    return [posts] + [home].compactMap(\.self)
  }
}
