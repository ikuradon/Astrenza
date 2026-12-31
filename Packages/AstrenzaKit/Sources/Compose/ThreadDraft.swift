import NostrKit

/// What the composer holds (docs/spec.md, "Threads"): one post, or several that are posted one after the other, each as
/// an answer to the one before.
public struct ThreadDraft: Hashable, Sendable {
  /// Never empty.
  public private(set) var posts: [PostDraft]
  /// The account's own post the first one answers: it was the one before it, and is out.
  public private(set) var after: EventID?
  /// What the first one was signed as before it was handed over: it may be out, although the app ended before the draft
  /// said so.
  public var signed: EventID?
  /// Who posts it, when it is not the account whose draft it is. That one alone knows `after` and `signed`.
  public var account: PublicKey?

  /// Each is signed a second after the one before: more would be written in the future.
  public static let limit = 25

  public init(_ post: PostDraft = PostDraft()) { posts = [post] }

  /// There is nothing to keep. A post that is not the first of its draft always is something: its pictures name it.
  public var isEmpty: Bool {
    after == nil && signed == nil && account == nil && posts.count == 1 && posts[0].isEmpty && posts[0].id.isEmpty
  }

  /// The names and emoji of one post are those of all.
  public subscript(index: Int) -> PostDraft {
    get { posts[index] }
    set {
      posts[index] = newValue
      for other in posts.indices where other != index { posts[other].share(newValue) }
    }
  }

  /// Puts an empty post after that one.
  public mutating func add(after index: Int) { posts.insert(posts[index].following(), at: index + 1) }

  public mutating func remove(at index: Int) {
    posts.remove(at: index)
    if posts.isEmpty { self = ThreadDraft() }
  }

  /// Only what `keep` makes of each post; nothing at all when that is none.
  public func compactMap(_ keep: (PostDraft) -> PostDraft?) -> ThreadDraft {
    var kept = self
    kept.posts = posts.compactMap(keep)
    return kept.posts.isEmpty ? ThreadDraft() : kept
  }

  /// The first one was posted as `id`: the next one answers it. Nothing is left once it was the last.
  public mutating func firstIsOut(as id: EventID) {
    posts.removeFirst()
    guard !posts.isEmpty else {
      self = ThreadDraft()
      return
    }
    (after, signed) = (id, nil)
  }

  /// The post before the first one was deleted: the rest stands where the thread did.
  public mutating func lastIsGone() { after = nil }
}

/// A text alone.
extension ThreadDraft: ExpressibleByStringLiteral {
  public init(stringLiteral text: String) { self.init(PostDraft(text)) }
}

/// As the store keeps it: the first post as a draft of one post always was, and what a thread has beside it.
extension ThreadDraft: Codable {
  private enum CodingKeys: String, CodingKey {
    case more, after, signed, account
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    func id(_ key: CodingKeys) -> EventID? {
      (try? values.decodeIfPresent(String.self, forKey: key)).flatMap(EventID.init(hex:))
    }
    let more = try? values.decodeIfPresent([PostDraft].self, forKey: .more)
    posts = [try PostDraft(from: decoder)] + (more ?? [])
    (after, signed) = (id(.after), id(.signed))
    account = (try? values.decodeIfPresent(String.self, forKey: .account)).flatMap(PublicKey.init(hex:))
  }

  public func encode(to encoder: any Encoder) throws {
    try posts[0].encode(to: encoder)
    var values = encoder.container(keyedBy: CodingKeys.self)
    if posts.count > 1 { try values.encode(Array(posts.dropFirst()), forKey: .more) }
    try values.encodeIfPresent(after?.hex, forKey: .after)
    try values.encodeIfPresent(signed?.hex, forKey: .signed)
    try values.encodeIfPresent(account?.hex, forKey: .account)
  }
}
