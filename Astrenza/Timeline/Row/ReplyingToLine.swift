import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// How the rows of a list say what a reply answers.
enum ReplyingTo {
  /// A tap opens the post answered.
  case opens
  /// The post answered stands above, and a tap goes up to it.
  case goesUp
  /// The row's place says it already.
  case hidden
}

extension EnvironmentValues {
  @Entry var replyingTo = ReplyingTo.opens
}

/// What a reply answers, above its text: "Replying to" and a name, and one line of that post, or why it does not show.
/// Two lines whatever is known of it, since most of it arrives late; nothing for a post that answers none.
struct ReplyingToLine: View {
  let answered: HomeAnswered?
  @Environment(\.replyingTo) private var place
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.replyContextHeight
  @ScaledMetric(relativeTo: .footnote) private var column: CGFloat = 18

  var body: some View {
    if let answered, place != .hidden {
      Button {
        if place == .goesUp { actions.perform(.conversation(.showParent)) } else { actions.openNote(answered.opens) }
      } label: {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 0) {
            Image(systemName: "arrowshape.turn.up.left").imageScale(.small)
              .frame(width: column, alignment: .leading)
              .accessibilityHidden(true)
            whom(answered)
          }
          .frame(height: height)
          said(answered.card).padding(.leading, column).frame(height: height)
        }
        .font(.role(.detail))
        .foregroundStyle(.textSecondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("row.replyingTo")
    }
  }

  private func whom(_ answered: HomeAnswered) -> Text {
    guard let author = answered.author else { return Text("Replying to a post") }
    return Text("Replying to \(answered.name ?? HomeKeyLabel.short(author))")
  }

  func said(_ card: HomeCardNote) -> Text { card.line(dynamicTypeSize) }
}

extension HomeCardNote {
  /// One line of the post, or why it does not show. `drawsEmoji`: custom ones as pictures, not as they were written.
  @MainActor func line(_ size: DynamicTypeSize, drawsEmoji: Bool = true) -> Text {
    if isMuted { return Text("Muted") }
    switch state {
    case .loading: return Text("Loading post")
    // One line has no room for the sentence a post's detail has.
    case .notFound where ResolverDisplay.shared.ownRelaysOnly: return Text("Not found on your relays")
    case .notFound: return Text("This post could not be found")
    case .failed: return Text("This post could not be loaded")
    case .muted: return Text("Muted")
    case .note(let note):
      if note.isDeleted { return Text("This post was deleted") }
      guard let post else { return Text("This kind of post cannot be shown yet (kind \(String(note.kind)))") }
      return Self.line(of: post, size, drawsEmoji: drawsEmoji)
    }
  }

  @MainActor private static func line(of post: HomePost, _ size: DynamicTypeSize, drawsEmoji: Bool) -> Text {
    if let warning = post.contentWarning {
      return warning.isEmpty ? Text("Content warning") : Text("Content warning: \(warning)")
    }
    if case .media(let media) = post.body, let first = media.first {
      return first.isVideo ? Text("Video") : Text("Picture")
    }
    guard !post.runs.isEmpty else {
      if post.article != nil { return Text("Article") }
      return post.quote?.address == nil ? Text("Quotes another post") : Text("Quotes an article")
    }
    // A link in the text would take the taps that open the post.
    let runs = post.runs.map { run in
      if case .emoji = run, drawsEmoji {
        run
      } else {
        HomeTextRun.text(HomeRichText.label(run, names: post.mentionNames))
      }
    }
    return HomeRichText.text(runs, style: .footnote, size: size) { ResolverDisplay.shared.image($0, .emoji) }
  }
}
