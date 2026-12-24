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
    case .home(let person): String(localized: "\(names[person] ?? HomeKeyLabel.short(person))’s Home")
    case .hashtag(let hashtag): NotSentSection.line("#\(hashtag)")
    }
  }
}

extension UserTimeline {
  var symbol: String {
    switch subject {
    case .home: TimelineOrigin.person.symbol
    case .hashtag: TimelineOrigin.hashtag.symbol
    case nil: condition?.symbol ?? ""
    }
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
    switch sort {
    case .media: "photo"
    case .links: "link"
    case .reposts: "arrow.2.squarepath"
    case .everything: words == nil && without == nil ? "globe" : "text.magnifyingglass"
    }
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
