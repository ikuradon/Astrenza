/// The kinds of events that stand for what somebody posted.
public enum PostKinds {
  /// A long text with a title (NIP-23), named by its address (`PostName`).
  public static let article = 30_023
  /// Drawn as a post: a note, a picture post (NIP-68), a comment (NIP-22) and an article. Timelines list only the first;
  /// the others show where a post names one: in a card, in the line that says what it answers, and in its conversation.
  public static let drawn: Set<Int> = [1, 20, 1111, article]
  /// What a post may name by id: the kinds above, reposts, videos (NIP-71), polls (NIP-88), highlights (NIP-84) and
  /// articles (NIP-23). Never every kind: a quoted profile, follow list or relay list would be stored by it and then
  /// count as that person's.
  public static let named = [1, 6, 16, 20, 21, 22, 1068, 1111, 9802, article]
}

extension Event {
  public var isDrawnAsPost: Bool { PostKinds.drawn.contains(kind) }

  /// What a post says: its content, below the title a picture post may have (NIP-68), which some clients repeat in it.
  /// Of an article, what the app shows of it: its title and its summary.
  public var postText: String {
    if let article = ArticleFacts(event: self) {
      return [article.title, article.summary].compactMap(\.self).joined(separator: "\n")
    }
    guard kind == 20, let title = tags.first(where: { $0.name == "title" })?.value,
      !title.allSatisfy(\.isWhitespace), !content.hasPrefix(title)
    else { return content }
    return content.isEmpty ? title : "\(title)\n\(content)"
  }
}
