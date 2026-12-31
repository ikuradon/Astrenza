import ContentParser
import NostrKit

/// Why a post that looks like spam is one line (docs/spec.md, "Search and hashtags").
public enum SpamReason: Hashable, Sendable {
  case manyHashtags
  case repeatedText
  /// Its author has as many whole posts in the list as anybody may have around its time.
  case manyPosts
}

/// What looks like spam in a list of anybody's posts: a hashtag's, or what a search finds. The rules look at each post
/// alone; whether a list has a text already, and how many posts of one person, is for the list to say (`ListedSpam`).
public struct SpamRules: Sendable {
  // The numbers, all of them here: they are to be tuned.
  /// Different hashtags a post may have, those its list is about not counted. Measured on public posts: of those with
  /// more than 5 or 8, no more were spam than of all the others.
  static let mostHashtags = 10
  /// Letters a text has at least to count as repeated: many people write the same short one.
  static let fewestLetters = 40
  /// The same for Chinese characters and kana, which say more each.
  static let fewestHanAndKana = 20
  /// Posts of one person a list holds whole within `postsSpan`, before one more folds.
  public static let mostPosts = 5
  /// 24 hours, in seconds.
  static let postsSpan: Int64 = 86_400

  /// They fold nothing. Not the same as none: a list that had others unfolds by these at its next pull.
  public static let off = SpamRules()

  /// The account and those it follows: their posts are never folded.
  private let known: Set<PublicKey>
  private let hashtags: Set<[Unicode.Scalar]>
  private let foldsManyPosts: Bool
  private let isOff: Bool

  /// `hashtags`: those the list is about. `foldsManyPosts`: many posts by one person fold as well.
  public init(known: Set<PublicKey>, hashtags: [String] = [], foldsManyPosts: Bool = false) {
    self.known = known
    self.hashtags = Set(hashtags.map { MuteText($0).scalars })
    self.foldsManyPosts = foldsManyPosts
    isOff = false
  }

  private init() { (known, hashtags, foldsManyPosts, isOff) = ([], [], false, true) }

  /// What the rules see in each post among `events`.
  public func signs(in events: [Event]) -> [EventID: SpamSigns] {
    var signs: [EventID: SpamSigns] = [:]
    for event in events where event.kind == 1 {
      guard !isOff else {
        signs[event.id] = .ignored
        continue
      }
      let content = NoteContent(event: event)
      let isKnown = known.contains(event.pubkey)
      signs[event.id] = SpamSigns(
        isKnown: isKnown, hasManyHashtags: hasManyHashtags(event, content), text: Self.text(content),
        isCounted: foldsManyPosts && !isKnown)
    }
    return signs
  }

  /// Those among `events` that a list of all of them would show as one line, whichever comes first being the whole one.
  public func folded(among events: [Event]) -> Set<EventID> {
    var list = ListedSpam()
    list.learn(signs(in: events))
    let posts = events.compactMap { $0.kind == 1 ? HomePost(event: $0) : nil }
      .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    return Set(
      posts.compactMap { post in
        let isHeld = list.first(sayingTheSameAs: post.id).map { _ in true } ?? false
        let nearby = list.whole(near: post).count
        return list.reason(for: post, isFirstHeld: isHeld, wholeNearby: nearby).map { _ in post.id }
      })
  }

  /// Its tags and the hashtags in its text, each once.
  private func hasManyHashtags(_ event: Event, _ content: NoteContent) -> Bool {
    let written = content.parts.compactMap { part in
      if case .hashtag(let hashtag) = part.kind { hashtag.name } else { nil }
    }
    let names = Set((event.tags(named: "t").compactMap(\.value) + written).map { MuteText($0).scalars })
    return names.count { !$0.isEmpty && !hashtags.contains($0) } > Self.mostHashtags
  }

  /// The text without links, mentions, hashtags, custom emoji and white space, when enough letters are left.
  private static func text(_ content: NoteContent) -> Int? {
    let written = content.parts.filter { $0.kind == .text }.map { content[$0] }.joined()
    let scalars = MuteText(written).scalars.filter { $0 != " " }
    let letters = scalars.filter(\.properties.isAlphabetic)
    // The long vowel mark is in no script of its own.
    let hanAndKana = letters.count { $0.isHanOrKana || $0 == "ー" }
    // A text in both needs its share of each.
    let share = (letters.count - hanAndKana) * fewestHanAndKana + hanAndKana * fewestLetters
    return share >= fewestLetters * fewestHanAndKana ? scalars.hashValue : nil
  }
}

/// What the rules see in one post, whoever wrote it.
public struct SpamSigns: Hashable, Sendable {
  /// Of a post that is whole whatever it says, and that no other one is judged by.
  static let ignored = SpamSigns(isKnown: true, hasManyHashtags: false, text: nil, isCounted: false)

  /// By the account or somebody it follows.
  let isKnown: Bool
  let hasManyHashtags: Bool
  /// Stands for the text, the same for posts that say the same; `nil`: it is too short to tell. A hash, since a list
  /// keeps one for every post it read.
  let text: Int?
  /// Only so many posts of its author are whole.
  let isCounted: Bool

  /// `hasRoom`: the list may have one more whole post of its author.
  fileprivate func reason(isRepeated: Bool, hasRoom: Bool) -> SpamReason? {
    if isKnown { return nil }
    if hasManyHashtags { return .manyHashtags }
    if isRepeated { return .repeatedText }
    return isCounted && !hasRoom ? .manyPosts : nil
  }
}

/// What a list knows about spam among its posts. It lives as long as the list: another one judges again.
struct ListedSpam: Sendable {
  private var signs: [EventID: SpamSigns] = [:]
  /// The whole post that said each text first. Not one that is a line for another reason: nobody could read the text.
  private var first: [Int: EventID] = [:]
  /// The posts judged whole that count towards `SpamRules.mostPosts`, by author and time. What is near a post is in its
  /// own stretch of time and the two beside it, and each holds a few at most: a post costs the same however many its
  /// author has in the list.
  private var whole: [Stretch: Set<HomeOrder>] = [:]

  private struct Stretch: Hashable {
    let author: PublicKey
    let number: Int64

    init(_ author: PublicKey, _ createdAt: Int64) {
      (self.author, number) = (author, createdAt / SpamRules.postsSpan)
    }

    private init(author: PublicKey, number: Int64) { (self.author, self.number) = (author, number) }

    var withNeighbours: [Stretch] { (number - 1...number + 1).map { Stretch(author: author, number: $0) } }
  }

  /// Newer signs replace older ones: the account may follow somebody else by now.
  mutating func learn(_ signs: [EventID: SpamSigns]) { self.signs.merge(signs) { $1 } }

  /// The whole post that said the text of `id` first, itself perhaps.
  func first(sayingTheSameAs id: EventID) -> EventID? { signs[id]?.text.flatMap { first[$0] } }

  /// The posts of its author judged whole within `SpamRules.postsSpan` before or after `post`, where these count. The
  /// list may have lost some of them since (`forget`).
  func whole(near post: HomePost) -> [HomeOrder] {
    guard signs[post.id]?.isCounted == true else { return [] }
    // The author chose the times: these are of three neighbouring stretches, so no difference overflows.
    return Stretch(post.author, post.createdAt).withNeighbours.flatMap { whole[$0] ?? [] }
      .filter { $0.id != post.id && abs($0.createdAt - post.createdAt) <= SpamRules.postsSpan }
  }

  /// Those of `whole(near:)` that are no whole posts of the list any more.
  mutating func forget(_ posts: [HomeOrder], by author: PublicKey) {
    for post in posts { whole[Stretch(author, post.createdAt)]?.remove(post) }
  }

  /// Why the post the list takes or has is one line; `nil`: it is whole. The first whole post with a text stays so for
  /// as long as the list holds it (`isFirstHeld`), whatever comes after it, and so does one of the few of its author.
  /// `wholeNearby`: how many of `whole(near:)` the list holds.
  mutating func reason(for post: HomePost, isFirstHeld: Bool, wholeNearby: Int) -> SpamReason? {
    guard let signs = signs[post.id] else { return nil }
    let isRepeated = isFirstHeld && signs.text.map { first[$0] != post.id } ?? false
    let stretch = Stretch(post.author, post.createdAt)
    let wasWhole = whole[stretch]?.remove(post.order) != nil
    let reason = signs.reason(isRepeated: isRepeated, hasRoom: wasWhole || wholeNearby < SpamRules.mostPosts)
    if let text = signs.text, !isRepeated { first[text] = reason == nil ? post.id : nil }
    if reason == nil, signs.isCounted { whole[stretch, default: []].insert(post.order) }
    return reason
  }
}
