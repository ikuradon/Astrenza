import HomeTimeline
import NostrKit
import SwiftUI
import ZapCore

/// The action buttons under a post: reply, repost, react, zap, share, and the menu (docs/spec.md, "A post in a list"
/// and "Writing"), each at its own place (`PostBarPlace`) on every post, in lists and in the detail. The zap's is empty
/// for somebody who cannot be zapped and on the account's own posts. One no relay took says so instead of the buttons.
/// One height in every state, from the first frame on. They write through the account's writer, handed to the rows like
/// `TimelineRowActions`; a list without an account shows them disabled.
///
/// Plain buttons that open a dialog or a menu of their own, never a `Menu`: a finger that rests on one for a moment
/// could not scroll the list.
struct HomeActionBar: View {
  let post: HomePost
  /// The opened post of a detail: nothing here opens it again.
  var isOpened = false
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.postActionBarHeight
  @Environment(\.accountWriter) private var writer

  var body: some View {
    let isOwn = writer?.account == post.author
    // Only the account's posts can be unsent: the other bars do not follow the outbox and are not drawn again with it.
    let unsent = isOwn ? writer?.unsent[post.id] : nil
    Group {
      if let writer, unsent?.status == .failed {
        HomeNotSentBar(post: post.id, writer: writer)
      } else {
        HomeActionButtons(
          post: post, isOpened: isOpened, writer: writer, isOwn: isOwn, waitingSince: unsent?.createdAt)
      }
    }
    .frame(height: height)
  }
}

private struct HomeActionButtons: View {
  let post: HomePost
  let isOpened: Bool
  let writer: AccountWriter?
  let isOwn: Bool
  /// When the account wrote it, while no relay has it yet.
  let waitingSince: Int64?
  @State private var anchor = PostBarAnchor()
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    PostBarLayout {
      Button {
        writer?.compose(at: .reply(to: post.id))
      } label: {
        HomeActionIcon(symbol: "bubble.left")
      }
      .accessibilityLabel("Reply")
      .accessibilityIdentifier("row.action.reply")
      .pressMenu(menu, at: .reply)
      HomeRepostButton(post: post.id, writer: writer).pressMenu(menu, at: .repost)
      HomeReactButton(post: post.id, writer: writer).pressMenu(menu, at: .react)
      zap
      Button {
        Task { await writer?.share(post.id, by: post.author) }
      } label: {
        HomeActionIcon(symbol: "square.and.arrow.up")
      }
      .accessibilityLabel("Share")
      .accessibilityIdentifier("row.action.share")
      .pressMenu(menu, at: .share)
      Button {
        if let menu { anchor.open(PostMenuItem.menu(menu.more)) }
      } label: {
        HomeActionIcon(symbol: "ellipsis")
      }
      .accessibilityLabel("More")
      .accessibilityIdentifier("row.action.more")
      .pressMenu(menu, at: .more)
    }
    .background { PostBarAnchorArea(anchor: anchor) }
    .buttonStyle(QuietButtonStyle())
    .disabled(writer == nil)
    // Larger symbols would only widen the gaps between the icons and the text above them.
    .font(.system(size: 15))
    .imageScale(.medium)
    .foregroundStyle(.secondary)
  }

  private var menu: PostMenu? {
    writer.map { PostMenu(post: post, writer: $0, open: isOpened ? nil : actions.openNote) }
  }

  @ViewBuilder private var zap: some View {
    if let waitingSince {
      HomeWaitingSign(since: waitingSince)
    } else if ZapFeature.isOn, !isOwn, post.profile?.takesZaps == true {
      Button {
        writer?.zap(post.author, for: post.id)
      } label: {
        HomeActionIcon(symbol: "bolt")
      }
      .accessibilityLabel("Zap")
      .accessibilityIdentifier("row.action.zap")
      .pressMenu(menu, at: .zap)
    } else {
      // Its place stays: the bolt comes late with the profile.
      Color.clear.accessibilityHidden(true).allowsHitTesting(false)
    }
  }
}

private struct HomeActionIcon: View {
  let symbol: String

  var body: some View {
    Image(systemName: symbol)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
  }
}

/// Asks once, and offers to take the repost back once it is done; a quote is written in the composer.
private struct HomeRepostButton: View {
  let post: EventID
  let writer: AccountWriter?
  @State private var asked: EventID?

  var body: some View {
    let isReposted = writer?.activity.isReposted(post) ?? false
    Button {
      if writer?.canWrite == true { asked = post } else { writer?.problem = .readOnly }
    } label: {
      HomeActionIcon(symbol: "arrow.2.squarepath")
        .foregroundStyle(isReposted ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
    }
    .accessibilityLabel("Repost")
    .accessibilityAddTraits(isReposted ? .isSelected : [])
    .accessibilityIdentifier("row.action.repost")
    .rowDialog(for: $asked) { post in
      if writer?.activity.isReposted(post) == true {
        Button("Undo repost", role: .destructive) { Task { await writer?.undoRepost(of: post) } }
      } else {
        Button("Repost") { Task { await writer?.repost(post) } }
      }
      Button("Quote") { writer?.compose(at: .quote(of: post)) }
    }
  }
}

extension View {
  /// A dialog at a row's button. It keeps the post it was opened for: the row's cell may draw another one by the time
  /// it is answered.
  fileprivate func rowDialog(
    for post: Binding<EventID?>, @ViewBuilder actions: @escaping (EventID) -> some View
  ) -> some View {
    confirmationDialog(
      "Post", isPresented: Binding(get: { post.wrappedValue != nil }, set: { if !$0 { post.wrappedValue = nil } }),
      titleVisibility: .hidden, presenting: post.wrappedValue, actions: actions)
  }
}

/// The heart: a tap fills it, a second one takes the reaction back.
private struct HomeReactButton: View {
  let post: EventID
  let writer: AccountWriter?
  /// Counts the taps, not the reactions: a cell that takes over another post must not tick or bounce.
  @State private var taps = 0

  var body: some View {
    let isReacted = writer?.activity.isReacted(post) ?? false
    Button {
      if writer?.canWrite == true { taps += 1 }
      Task { await writer?.toggleReaction(to: post) }
    } label: {
      HomeActionIcon(symbol: isReacted ? "heart.fill" : "heart")
        .foregroundStyle(isReacted ? AnyShapeStyle(.pink) : AnyShapeStyle(.secondary))
        .symbolEffect(.bounce, value: taps)
    }
    .sensoryFeedback(.impact(weight: .light), trigger: taps)
    .accessibilityLabel("React")
    .accessibilityAddTraits(isReacted ? .isSelected : [])
    .accessibilityHint(isReacted ? Text("Takes your reaction back") : Text(verbatim: ""))
    .accessibilityIdentifier("row.action.react")
  }
}

/// A post on its way for longer than a moment: most are sent before anybody looks, and would only flash it.
private struct HomeWaitingSign: View {
  let since: Int64
  @State private var isShown = false

  private static let moment = 5.0

  var body: some View {
    Image(systemName: "clock")
      .font(.system(size: 12))
      .opacity(isShown ? 1 : 0)
      .accessibilityLabel("Not sent yet")
      .accessibilityHidden(!isShown)
      .accessibilityIdentifier("row.waiting")
      .task(id: since) {
        // Not longer than a moment from now, whatever the clock says.
        let left = min(Double(since) + Self.moment - Date.now.timeIntervalSince1970, Self.moment)
        isShown = left <= 0
        guard left > 0, (try? await Task.sleep(for: .seconds(left))) != nil else { return }
        isShown = true
      }
  }
}

/// A post of the account no relay took, in the action buttons' place and height. Discarding it loses its text, so that
/// asks first.
private struct HomeNotSentBar: View {
  let post: EventID
  let writer: AccountWriter
  @State private var asked: EventID?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 20) {
        sign
        Spacer(minLength: 0)
        buttons(post)
      }
      // Large text: one button opens the two.
      HStack(spacing: 0) {
        sign
        Spacer(minLength: 8)
        Button {
          asked = post
        } label: {
          Image(systemName: "ellipsis.circle").frame(minWidth: 44, maxHeight: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Try again or discard")
        .accessibilityIdentifier("row.notSent.more")
        .rowDialog(for: $asked) { buttons($0) }
      }
    }
    .font(.footnote.weight(.medium))
    .lineLimit(1)
    .buttonStyle(.borderless)
  }

  private var sign: some View {
    Label("Not sent", systemImage: "exclamationmark.circle").labelIconToTitleSpacing(4).foregroundStyle(.red)
      .accessibilityIdentifier("row.notSent")
  }

  @ViewBuilder private func buttons(_ post: EventID) -> some View {
    Button {
      Task { await writer.retry(post) }
    } label: {
      Text("Try again").frame(maxHeight: .infinity).contentShape(Rectangle())
    }
    .accessibilityIdentifier("row.notSent.retry")
    Button(role: .destructive) {
      writer.discarding = post
    } label: {
      Text("Discard").frame(maxHeight: .infinity).contentShape(Rectangle())
    }
    .accessibilityIdentifier("row.notSent.discard")
  }
}

private struct QuietButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.4 : 1)
  }
}
