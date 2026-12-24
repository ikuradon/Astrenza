import NostrKit
import SwiftUI
import ZapCore

/// The action buttons under a post: reply, repost, react, zap, share (docs/spec.md, "A post in a list" and "Writing").
/// A post of the account's own has a menu in the zap's place, since nobody zaps themselves, and one no relay took says
/// so instead of the buttons. One height in every state, from the first frame on. They write through the account's
/// writer, handed to the rows like `TimelineRowActions`; a list without an account shows them disabled.
///
/// Plain buttons that open a dialog, never a `Menu`: a finger that rests on one for a moment could not scroll the list.
struct HomeActionBar: View {
  let post: EventID
  let author: PublicKey
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.postActionBarHeight
  @Environment(\.accountWriter) private var writer

  var body: some View {
    let isOwn = writer?.account == author
    // Only the account's posts can be unsent: the other bars do not follow the outbox and are not drawn again with it.
    let unsent = isOwn ? writer?.unsent[post] : nil
    Group {
      if let writer, unsent?.status == .failed {
        HomeNotSentBar(post: post, writer: writer)
      } else {
        HomeActionButtons(
          post: post, author: author, writer: writer, isOwn: isOwn, waitingSince: unsent?.createdAt, height: height)
      }
    }
    .frame(height: height)
  }
}

private struct HomeActionButtons: View {
  let post: EventID
  let author: PublicKey
  let writer: AccountWriter?
  let isOwn: Bool
  /// When the account wrote it, while no relay has it yet.
  let waitingSince: Int64?
  let height: CGFloat

  var body: some View {
    HStack(spacing: 0) {
      Group {
        Button {
          writer?.compose(at: .reply(to: post))
        } label: {
          HomeActionIcon(symbol: "bubble.left", height: height)
        }
        .accessibilityLabel("Reply")
        .accessibilityIdentifier("row.action.reply")
        HomeRepostButton(post: post, writer: writer, height: height)
        HomeReactButton(post: post, writer: writer, height: height)
        if isOwn {
          HStack(spacing: 0) {
            HomeOwnPostMenu(post: post, writer: writer, height: height)
            if let waitingSince { HomeWaitingSign(since: waitingSince) }
          }
        } else {
          Button {
            writer?.zap(author, for: post)
          } label: {
            HomeActionIcon(symbol: "bolt", height: height)
          }
          .disabled(!ZapFeature.isOn)
          .accessibilityLabel("Zap")
          .accessibilityIdentifier("row.action.zap")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // At the column's end, below the post's time.
      Button {
        Task { await writer?.share(post, by: author) }
      } label: {
        HomeActionIcon(symbol: "square.and.arrow.up", height: height, alignment: .trailing)
      }
      .accessibilityLabel("Share")
      .accessibilityIdentifier("row.action.share")
    }
    .buttonStyle(QuietButtonStyle())
    .disabled(writer == nil)
    // Larger symbols would only widen the gaps between the icons and the text above them.
    .font(.system(size: 15))
    .imageScale(.medium)
    .foregroundStyle(.secondary)
  }
}

private struct HomeActionIcon: View {
  let symbol: String
  let height: CGFloat
  var alignment = Alignment.leading

  var body: some View {
    Image(systemName: symbol)
      .frame(minWidth: 44, minHeight: height, alignment: alignment)
      .contentShape(Rectangle())
  }
}

/// Asks once, and offers to take the repost back once it is done; a quote is written in the composer.
private struct HomeRepostButton: View {
  let post: EventID
  let writer: AccountWriter?
  let height: CGFloat
  @State private var asked: EventID?

  var body: some View {
    let isReposted = writer?.activity.isReposted(post) ?? false
    Button {
      if writer?.canWrite == true { asked = post } else { writer?.problem = .readOnly }
    } label: {
      HomeActionIcon(symbol: "arrow.2.squarepath", height: height)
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
  let height: CGFloat
  /// Counts the taps, not the reactions: a cell that takes over another post must not tick or bounce.
  @State private var taps = 0

  var body: some View {
    let isReacted = writer?.activity.isReacted(post) ?? false
    Button {
      if writer?.canWrite == true { taps += 1 }
      Task { await writer?.toggleReaction(to: post) }
    } label: {
      HomeActionIcon(symbol: isReacted ? "heart.fill" : "heart", height: height)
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

private struct HomeOwnPostMenu: View {
  let post: EventID
  let writer: AccountWriter?
  let height: CGFloat
  @State private var asked: EventID?

  var body: some View {
    Button {
      asked = post
    } label: {
      HomeActionIcon(symbol: "ellipsis", height: height)
    }
    .accessibilityLabel("More")
    .accessibilityIdentifier("row.action.more")
    .rowDialog(for: $asked) { post in
      Button("Delete post", role: .destructive) { writer?.deleting = post }
    }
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
