import HomeTimeline
import SwiftUI
import SyncCore
import TimelineSources

/// A row of a post's detail, with its own margins: the lines that join the posts run over the whole height of a row.
struct PostThreadRowView: View {
  let row: PostThreadRow
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    switch row {
    case .earlier(let count):
      PostEarlierRow(count: count) { actions.perform(.conversation(.showEarlier)) }
    case .parent(let place, let continues):
      PostPlaceRow(place: place)
        .background(alignment: .topLeading) { PostThreadLine(above: continues, below: true).padding(.leading, 16) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("post.parent")
    case .opened(let place, let isReply, let part):
      if let post = place.post {
        PostDetailOpenedPost(post: post, part: part, isReply: isReply)
      } else {
        PostPlaceRow(place: place)
          .background(alignment: .topLeading) {
            if isReply { PostThreadLine(above: true, below: false).padding(.leading, 16) }
          }
      }
    case .card(_, let card):
      PostDetailCard(card: card)
    case .reactions(let reactions):
      PostReactionsRow(reactions: reactions)
    case .replies(let replies):
      PostRepliesHeader(replies: replies)
    case .reply(let place):
      PostPlaceRow(place: place)
        .background { PostReplyLines(entry: place.entry).padding(.horizontal, 16) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("post.reply")
    case .end(let status, let isEmpty):
      PostThreadEndRow(status: status, isEmpty: isEmpty) { actions.perform(.conversation(.askAgain)) }
    }
  }
}

/// A post above or below the opened one as in every list, or the reason why its place shows none; a reply is indented.
private struct PostPlaceRow: View {
  let place: PostThreadPlace
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.rowLook) private var look

  var body: some View {
    Group {
      if let post = place.post {
        HomePostRowContent(post: post)
          .environment(\.replyingTo, place.entry.saysWhom ? .opens : .hidden)
      } else {
        PostMissingRow(missing: place.entry.missing ?? .loading)
      }
    }
    .padding(.leading, CGFloat(place.entry.depth) * PostReplyLines.step(at: dynamicTypeSize))
    .padding(.horizontal, 16)
    .padding(.top, look.margin)
    // The action buttons under a post bring room of their own.
    .padding(
      .bottom, place.post.map { $0.mute.isOneLine } ?? true ? look.margin : TimelineLayoutPolicy.postBottomPadding
    )
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The lines between a reply and what it answers, over the row's height (`PostThread.Lines`): one hangs from the picture
/// of a post down to each answer to it, and turns to the answer's picture.
struct PostReplyLines: View {
  let entry: PostThread.Entry
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.rowLook) private var look

  /// How far a reply is indented for each level: less where large text needs the width.
  static func step(at size: DynamicTypeSize) -> CGFloat { size.isAccessibilitySize ? 12 : 24 }

  var body: some View {
    let step = Self.step(at: dynamicTypeSize)
    PostReplyLinesShape(lines: entry.lines, depth: entry.depth, step: step, avatar: avatar, margin: look.margin)
      .stroke(Color.gray.opacity(0.3), style: StrokeStyle(lineWidth: 2))
      .accessibilityHidden(true)
  }
}

private struct PostReplyLinesShape: Shape {
  let lines: PostThread.Lines
  let depth: Int
  let step: CGFloat
  let avatar: CGFloat
  /// The row's, above the picture.
  let margin: CGFloat

  func path(in rect: CGRect) -> Path {
    var path = Path()
    func line(_ level: Int, from top: CGFloat, to bottom: CGFloat) {
      let x = rect.minX + CGFloat(level) * step + min(avatar / 2, step - 6)
      path.move(to: CGPoint(x: x, y: rect.minY + top))
      path.addLine(to: CGPoint(x: x, y: rect.minY + bottom))
    }
    // A gap between a picture and a line, and how round a turn is.
    let (gap, radius) = (CGFloat(4), CGFloat(6))
    let middle = margin + avatar / 2
    for level in lines.passing { line(level, from: 0, to: rect.height) }
    switch lines.top {
    case .none: break
    case .straight: line(depth, from: 0, to: margin - gap)
    case .branch(let continues):
      line(depth - 1, from: 0, to: middle - radius)
      let end = CGPoint(x: rect.minX + CGFloat(depth) * step, y: rect.minY + middle)
      if let turn = path.currentPoint { path.addQuadCurve(to: end, control: CGPoint(x: turn.x, y: end.y)) }
      if continues { line(depth - 1, from: middle - radius, to: rect.height) }
    }
    if lines.hangs { line(depth, from: margin + avatar + gap, to: rect.height) }
    return path
  }
}

/// Under the replies, in one height whatever it says: what asking for them is doing, and a button where a tap asks
/// again or for more.
private struct PostThreadEndRow: View {
  let status: ConversationWalk.Status
  /// There are no replies: the line above them says what is asked for.
  let isEmpty: Bool
  let ask: () -> Void
  @Environment(\.firstPosts) private var asked
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.homeGapRowHeight

  var body: some View {
    switch status {
    case .looking where !isEmpty:
      let share = LoadingShare(asked?.answers)
      HStack(spacing: 6) {
        LoadingPlanet(size: .small, share: share).accessibilityHidden(true)
        Text("Looking for more replies").font(.callout.weight(.medium)).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .accessibilityElement(children: .combine)
      .accessibilityValue(share)
      .accessibilityIdentifier("post.end")
    case .looking, .complete:
      Color.clear.frame(height: height).accessibilityHidden(true)
    case .unanswered:
      button("Try again", symbol: "arrow.clockwise", reason: Text("Some relays did not answer"))
    case .more:
      button("Load more replies", symbol: "arrow.down.circle", reason: Text("There may be more replies"))
    }
  }

  private func button(_ title: LocalizedStringKey, symbol: String, reason: Text) -> some View {
    Button(action: ask) {
      VStack(spacing: 2) {
        Label(title, systemImage: symbol)
          .labelIconToTitleSpacing(6)
          .font(.callout.weight(.medium))
          .foregroundStyle(.tint)
        reason.font(.caption).foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("post.end")
  }
}
