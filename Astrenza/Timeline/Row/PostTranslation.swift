import Foundation
import HomeTimeline
import Resolvers
import TimelineSources

/// "Translate" in a post's menu (docs/spec.md, "A post in a list"): the system's own sheet shows the translation, made
/// on the device. It is offered only for a post whose language is clear and none the user reads.
enum PostTranslation {
  private static let languages = PostLanguages(guesser: DeviceLanguageGuesser())

  /// `own`: the languages the user reads, those of the device's settings.
  static func isOffered(for post: HomePost, to own: [String] = Locale.preferredLanguages) -> Bool {
    guard !post.isCovered, !post.text.isEmpty else { return false }
    let own = Set(own.map { $0.prefix { $0 != "-" }.lowercased() })
    return !languages.languages(of: post.text).isSubset(of: own)
  }

  /// The text as the row shows it: a name for a person, and no code of a post.
  static func text(of post: HomePost) -> String {
    let words = post.runs.map { run -> String in
      switch run {
      case .text(let text), .hashtag(let text): text
      case .emoji(let shortcode, _): ":\(shortcode):"
      case .link(_, let url): url
      case .mention(let person): "@" + (post.mentionNames[person] ?? HomeKeyLabel.short(person))
      case .note: ""
      }
    }
    return words.joined().trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
