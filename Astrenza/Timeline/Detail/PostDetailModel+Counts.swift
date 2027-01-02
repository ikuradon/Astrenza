import HomeTimeline
import NostrKit
import RelayCore
import SyncCore
import TimelineSources

/// How much there is of what the app does not fetch to the end (docs/spec.md, "Post detail"): the relays that had more
/// say a number (NIP-45). Nobody else is asked, and nobody who did not just answer about the post.
extension PostDetailModel {
  /// The relays that had more than they were asked for.
  static func cutRelays(_ end: QueryEnd?) -> [RelayURL] {
    guard case .partial(let reasons) = end else { return [] }
    return reasons.reduce(into: []) { relays, reason in
      if case .cut(let relay, _) = reason, !relays.contains(relay) { relays.append(relay) }
    }
  }

  func countReactions(of post: EventID, on relays: [RelayURL], _ sync: any AccountSync) async {
    guard !relays.isEmpty else { return }
    async let reactions = sync.count(Filter(kinds: [7], tagValues: ["e": [post.hex]]), on: relays)
    async let reposts = sync.count(Filter(kinds: [6, 16], tagValues: ["e": [post.hex]]), on: relays)
    let counted = await (reactions: reactions, reposts: reposts)
    guard isCurrent(sync) else { return }
    (source.reactions.counted.reactions, source.reactions.counted.reposts) = (counted.reactions, counted.reposts)
  }

  /// `question`: one for the opened post itself, not for the start of its conversation.
  func countReplies(to question: ConversationWalk.Question, _ end: QueryEnd?, _ sync: any AccountSync) async {
    let relays = Self.cutRelays(end)
    guard question.isTop, !relays.isEmpty, let post = source.thread?.opened.id,
      question.spec.tags["e"] == [post.hex]
    else { return }
    let replies = await sync.count(Filter(kinds: [1], tagValues: ["e": [post.hex]]), on: relays)
    if isCurrent(sync) { source.reactions.counted.replies = replies }
  }
}
