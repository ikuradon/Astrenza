import NostrKit
import SwiftUI
import TimelineSources

/// The sheet over a post's detail, or over a list, with who did something with the post.
struct ReactionSheet: Identifiable {
  /// Of the detail it is open over, or the one made for it.
  let source: PostThreadSource
  let post: EventID
  let start: PostPeopleStart
  /// Whom the list begins with.
  var part: PostReactionsPart? { start.part }

  var id: ObjectIdentifier { ObjectIdentifier(source) }
}

/// The post an emoji is chosen for, in a detail and from every list (`WritingPresentation`).
struct EmojiRequest: Identifiable, Hashable {
  let id: EventID
}

extension AccountWriter {
  /// Opens the emoji to react with, or says why the account cannot.
  func chooseEmoji(for post: EventID) {
    guard canWrite else { return tell(.readOnly) }
    choosingEmoji = EmojiRequest(id: post)
  }
}

extension View {
  /// Shows who reacted to the post opened here. Over the screen itself, whose navigation opens a profile.
  func presentsReactions(of source: PostThreadSource?, closed: @escaping () -> Void = {}) -> some View {
    modifier(ReactionSheets(source: source, closed: closed))
  }
}

private struct ReactionSheets: ViewModifier {
  let source: PostThreadSource?
  let closed: () -> Void
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineOpenAuthor) private var openAuthor

  func body(content: Content) -> some View {
    content.sheet(item: shown) {
      writer?.sheetClosed()
      closed()
    } content: { sheet in
      PostPeopleView(
        source: sheet.source, post: sheet.post, start: sheet.start,
        open: { person in
          writer?.reacting = nil
          openAuthor.handler(person)
        }, writer: writer)
    }
  }

  private var shown: Binding<ReactionSheet?> {
    Binding(
      get: { writer?.reacting.flatMap { $0.source === source ? $0 : nil } },
      set: { if $0 == nil { writer?.reacting = nil } })
  }
}
