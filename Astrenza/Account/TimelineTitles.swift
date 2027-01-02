import Foundation
import HomeTimeline
import NostrKit
import Resolvers
import SyncCore
import TimelineSources

// What the user's own timelines are called on every screen (docs/spec.md, "Timelines").

extension TimelinesModel {
  /// The name of the timeline shown.
  var title: String { shown.map(title(of:)) ?? String(localized: "Home") }

  func title(of timeline: UserTimeline) -> String {
    timeline.name.isEmpty ? contentsTitle(of: timeline) : timeline.name
  }

  /// What it shows, which it goes by without a name of its own.
  func contentsTitle(of timeline: UserTimeline) -> String {
    let source = timeline.subject.map(title(of:))
    return [source, timeline.condition?.title].compactMap(\.self).joined(separator: " · ")
  }

  func title(of subject: TimelineSubject) -> String {
    switch subject {
    case .home(let person): String(localized: "\(name(of: person))’s Home")
    case .hashtags(let hashtags): Self.title(ofHashtags: hashtags)
    case .list(let address, _):
      shownLists[address]?.title.map(NotSentSection.line) ?? String(localized: "A list by \(name(of: address.pubkey))")
    case .filter(let filter): title(of: filter)
    }
  }

  /// As a title says it.
  func name(of person: PublicKey) -> String { petnames.mask?.name(of: person) ?? realName(of: person) }

  /// Where the user chose them: two people can be the same planet.
  func realName(of person: PublicKey) -> String { names[person] ?? HomeKeyLabel.short(person) }

  /// The words it searches for, the relays, people and hashtags it names, and that there is more to it.
  private func title(of filter: PostFilter) -> String {
    let posts = filter.posts
    var parts = posts.search.map { [NotSentSection.line($0)] } ?? []
    if !filter.relays.isEmpty { parts.append(Self.few(filter.relays.map(\.shownHost))) }
    if let people = posts.authors { parts.append(Self.few(people.map(name(of:)))) }
    if let hashtags = posts.tagValues["t"] { parts.append(Self.title(ofHashtags: hashtags)) }
    if posts.tagValues["p"] == [account.hex] { parts.append(String(localized: "Mentions of you")) }
    let isAllSaid = posts.tagValues.allSatisfy { $0.key == "t" || $0.key == "p" && $0.value == [account.hex] }
    if !isAllSaid { parts.append(String(localized: "Own filter")) }
    return parts.joined(separator: " · ")
  }

  static func title(ofHashtags hashtags: [String]) -> String {
    NotSentSection.line(hashtags.map { "#\($0)" }.joined(separator: " "))
  }

  /// So many people or relays are named in a title.
  static let namesShown = 2

  private static func few(_ names: [String]) -> String {
    let more = names.count - namesShown
    return names.prefix(namesShown).joined(separator: ", ") + (more > 0 ? " +\(more)" : "")
  }
}

extension UserTimeline {
  var symbol: String {
    if subject?.asked?.search != nil { return "magnifyingglass" }
    return subject.map { TimelineOrigin($0).symbol } ?? condition?.symbol ?? ""
  }
}

extension HomeCondition {
  /// All that it asks for, in a few words.
  var title: String {
    var parts: [String] = []
    if sort != .everything { parts.append(sort.title) }
    if let words { parts.append(words.text) }
    if let without { parts.append(String(localized: "without \(without.text)")) }
    if !languages.isEmpty { parts.append(TimelineLanguages.title(of: languages)) }
    return parts.joined(separator: " · ")
  }

  fileprivate var symbol: String {
    guard sort == .everything else { return sort.symbol }
    return words == nil && without == nil ? "globe" : "text.magnifyingglass"
  }
}

extension HomeCondition.Sort {
  var title: String {
    switch self {
    case .everything: String(localized: "Everything")
    case .media: String(localized: "Media")
    case .links: String(localized: "Links")
    case .reposts: String(localized: "Reposts")
    }
  }

  /// In the menu that narrows a timeline for a moment.
  var narrowingTitle: String {
    switch self {
    case .everything: String(localized: "Everything")
    case .media: String(localized: "Only pictures and videos")
    case .links: String(localized: "Only links")
    case .reposts: String(localized: "Only reposts")
    }
  }

  var symbol: String {
    switch self {
    case .everything: "square.stack"
    case .media: "photo"
    case .links: "link"
    case .reposts: "arrow.2.squarepath"
    }
  }
}

/// The languages a timeline can be asked for.
enum TimelineLanguages {
  /// Many people on Nostr write in them.
  private static let common = ["en", "ja", "zh", "ko", "es", "pt", "fr", "de", "it", "ru", "ar", "th"]

  /// The device's own first. What was chosen stays on the list, also when the device no longer has it.
  static func offered(chosen: Set<String>, device: [String] = Locale.preferredLanguages) -> [String] {
    let own = device.compactMap { Locale.Language(identifier: $0).languageCode?.identifier }
    var seen = Set<String>()
    return (own.filter(DeviceLanguageGuesser.languages.contains) + common + chosen.sorted())
      .filter { seen.insert($0).inserted }
  }

  static func name(of language: String) -> String {
    Locale.current.localizedString(forLanguageCode: language) ?? language
  }

  static func title(of languages: Set<String>) -> String {
    languages.map(name(of:)).sorted().formatted(.list(type: .or))
  }
}
