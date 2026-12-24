import NostrKit
import SwiftUI
import TimelineSources

/// A sheet over a post's detail: who reacted to the post, or the emoji to react with.
struct ReactionSheet: Identifiable {
  /// The detail it is open over.
  let source: PostThreadSource
  let post: EventID
  /// Whom the list begins with; nil: an emoji is chosen.
  let part: PostReactionsPart?

  var id: ObjectIdentifier { ObjectIdentifier(source) }
}

extension View {
  /// Shows the sheets about the reactions to the post opened here. Over the screen itself, whose navigation opens a
  /// profile.
  func presentsReactions(of source: PostThreadSource) -> some View { modifier(ReactionSheets(source: source)) }
}

private struct ReactionSheets: ViewModifier {
  let source: PostThreadSource
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineOpenAuthor) private var openAuthor

  func body(content: Content) -> some View {
    content.sheet(item: shown, onDismiss: writer?.sheetClosed) { sheet in
      if let part = sheet.part {
        PostPeopleView(source: sheet.source, post: sheet.post, first: part) { person in
          writer?.reacting = nil
          openAuthor.handler(person)
        }
      } else if let writer {
        EmojiPicker(emoji: writer.emoji, activity: writer.activity, post: sheet.post) { emoji in
          writer.reacting = nil
          Task { await writer.toggleReaction(to: sheet.post, with: emoji) }
        }
      }
    }
  }

  private var shown: Binding<ReactionSheet?> {
    Binding(
      get: { writer?.reacting.flatMap { $0.source === source ? $0 : nil } },
      set: { if $0 == nil { writer?.reacting = nil } })
  }
}
