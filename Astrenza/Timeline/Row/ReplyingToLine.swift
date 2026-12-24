import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// Whom the post of a row answers, set where the row's place does not say it, and what a tap on that does.
struct ReplyingTo {
  enum Action: Hashable {
    /// Opens the post answered.
    case open(EventID?)
    /// Goes up to it: it stands above the opened post.
    case showParent
  }

  let whom: PostThreadPlace.Whom
  let action: Action
}

extension EnvironmentValues {
  @Entry var replyingTo: ReplyingTo?
}

/// "Replying to" and a name, on one line above a post's text; nothing where the row need not say it. One height whatever
/// the name, which arrives late.
struct ReplyingToLine: View {
  @Environment(\.replyingTo) private var answered
  @Environment(\.timelineRowActions) private var actions
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.replyContextHeight

  var body: some View {
    if let answered {
      Button {
        switch answered.action {
        case .open(let post): if let post { actions.openNote(post) }
        case .showParent: actions.perform(.conversation(.showParent))
        }
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "arrowshape.turn.up.left").imageScale(.small).accessibilityHidden(true)
          text(answered.whom)
          Spacer(minLength: 0)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(height: height)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("row.replyingTo")
    }
  }

  private func text(_ whom: PostThreadPlace.Whom) -> Text {
    guard let author = whom.author else { return Text("Replying to a post") }
    let name = whom.name.flatMap { $0.isEmpty ? nil : $0 } ?? HomeKeyLabel.short(author)
    return Text("Replying to \(name)")
  }
}
