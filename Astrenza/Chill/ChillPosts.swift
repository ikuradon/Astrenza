import HomeTimeline
import NostrKit
import TimelineSources

/// A post as it drifts by over a scene: who wrote it and what it says, in plain words.
struct ChillPost: Equatable, Sendable {
  let id: EventID
  let author: PublicKey
  let name: String
  let text: String

  /// Longer than what two lines hold.
  private static let longest = 240

  /// Nil for one that does not come here: muted, folded, under a content warning, a reply, a repost, or without words of
  /// its own, such as a picture or a link alone.
  @MainActor init?(_ post: HomePost) {
    guard post.mute == .none, post.contentWarning == nil, post.answered == nil, post.crowd == nil else { return nil }
    switch post.body {
    case .text, .media: break
    case .repost, .activity: return nil
    }
    let hasWords = post.runs.contains { run in
      if case .text(let text) = run { return text.contains { $0.isLetter || $0.isNumber || $0.isSymbol } }
      return false
    }
    guard hasWords else { return nil }
    id = post.id
    author = post.author
    text = String(Self.line(post.runs, names: post.mentionNames).prefix(Self.longest))
    let name = post.profile.flatMap { profile in
      profile.name.map { Self.line(HomeEmojiText.runs($0, emoji: profile.emoji), names: [:]) }
    }
    self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? HomeKeyLabel.short(post.author)
  }

  /// On one line and without pictures.
  @MainActor private static func line(_ runs: [HomeTextRun], names: [PublicKey: String]) -> String {
    runs.map { run in
      if case .emoji = run { return "" }
      return HomeRichText.label(run, names: names)
    }
    .joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// Which planet stands for its writer: always the same one.
  var writer: Int { Int(author.hex.prefix(4), radix: 16) ?? 0 }
}

/// Picks the posts that drift by, from what the Home tab has in its list. It only looks: nothing is asked for, nothing
/// counts as read, and the list hears nothing of it.
@MainActor
final class ChillPosts {
  private let rows: () -> [TimelineRowModel]
  private var shown: Set<EventID> = []

  /// Only among the newest ones.
  private static let reach = 200

  init(rows: @escaping () -> [TimelineRowModel]) { self.rows = rows }

  /// One that was not here yet, by chance; nil: Home has none that fits.
  func next() -> ChillPost? {
    let posts = rows().prefix(Self.reach).compactMap { row -> HomePost? in
      if case .post(let post) = row.content { post } else { nil }
    }
    .shuffled()
    func first(but shown: Set<EventID>) -> ChillPost? {
      for post in posts where !shown.contains(post.id) { if let words = ChillPost(post) { return words } }
      return nil
    }
    var post = first(but: shown)
    if post == nil {
      // Once round: they come again.
      shown = []
      post = first(but: shown)
    }
    if let post { shown.insert(post.id) }
    return post
  }
}
