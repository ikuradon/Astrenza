import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import ZapCore

/// The action buttons under a post: reply, repost, react, zap, share, and the menu (docs/spec.md, "A post in a list"
/// and "Writing"), each at its own place (`PostBarPlace`) on every post, in lists and in the detail. The zap's is empty
/// for somebody who cannot be zapped and on the account's own posts. One no relay took says so instead of the buttons.
/// One height in every state, from the first frame on. They write through the account's writer, handed to the rows like
/// `TimelineRowActions`. A sample post and the composer's preview have no writer: there they do nothing, and look as in a
/// list.
///
/// Plain buttons that open a dialog or a menu of their own, never a `Menu`: a finger that rests on one for a moment
/// could not scroll the list.
///
/// Without them (`RowLook.Buttons`) what they tell stands before the post's time (`PostSigns`).
struct HomeActionBar: View {
  /// Larger symbols would only widen the gaps between the icons and the text above them.
  static let font = Font.system(size: 15)

  let post: HomePost
  /// The row the post is in, when it is not the post's own: a repost's.
  var row: EventID?
  /// The opened post of a detail: nothing here opens it again.
  var isOpened = false
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.postActionBarHeight
  @Environment(\.accountWriter) private var writer
  @Environment(\.rowLook) private var look

  var body: some View {
    let isOwn = writer?.account == post.author
    Group {
      if let writer, writer.isUnsent(post) {
        HomeNotSentBar(post: post.id, writer: writer)
      } else {
        HomeActionButtons(post: post, row: row, isOpened: isOpened, writer: writer, isOwn: isOwn)
      }
    }
    .frame(height: height * look.barScale)
  }
}

private struct HomeActionButtons: View {
  let post: HomePost
  let row: EventID?
  let isOpened: Bool
  let writer: AccountWriter?
  let isOwn: Bool
  @State private var anchor = PostBarAnchor()
  @Environment(\.repostMoment) private var repostMoment
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    PostBarLayout {
      Button {
        ButtonKind.sign.feel()
        writer?.answer(post)
      } label: {
        HomeActionIcon(symbol: "bubble.left")
      }
      .accessibilityLabel("Reply")
      .accessibilityIdentifier("row.action.reply")
      HomeRepostButton(post: post.id, isProtected: post.isProtected, writer: writer)
      HomeReactButton(post: post.id, writer: writer)
      zap
      Button {
        ButtonKind.sign.feel()
        Task { await writer?.share(post) }
      } label: {
        HomeActionIcon(symbol: "square.and.arrow.up")
      }
      .accessibilityLabel("Share")
      .accessibilityIdentifier("row.action.share")
      HomeMenuButton(post: post.id, writer: writer, menu: menu, anchor: anchor)
    }
    .background { PostBarAnchorArea(anchor: anchor) }
    .buttonStyle(BareSignStyle())
    .disabled(writer == nil)
    .font(HomeActionBar.font)
    .imageScale(.medium)
    .foregroundStyle(.secondary)
  }

  private var menu: PostMenu? {
    writer.map { writer in
      let open: @MainActor (PostName) -> Void = { [actions] in actions.openNote($0) }
      return PostMenu(
        post: post, row: row, repostMoment: repostMoment, writer: writer, open: isOpened ? nil : open,
        perform: actions.perform)
    }
  }

  @ViewBuilder private var zap: some View {
    // Without a writer nobody can say that the post is not the account's own.
    if ZapFeature.isOn, writer != nil, !isOwn, post.profile?.takesZaps == true {
      Button {
        ButtonKind.sign.feel()
        writer?.zap(post.author, for: post.id)
      } label: {
        HomeActionIcon(symbol: "bolt")
      }
      .accessibilityLabel("Zap")
      .accessibilityIdentifier("row.action.zap")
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

/// Asks once, and offers to take the repost back once it is done; a quote is written in the composer. Grey for a
/// protected post: the dialog says why, and offers the quote alone.
private struct HomeRepostButton: View {
  let post: EventID
  let isProtected: Bool
  let writer: AccountWriter?
  @State private var asked: EventID?
  @State private var moment: PostMoment?

  var body: some View {
    let isReposted = writer?.activity.isReposted(post) ?? false
    let isRefused = isProtected && !isReposted
    Button {
      ButtonKind.sign.feel()
      if writer?.canWrite == true { asked = post } else { writer?.problem = .readOnly }
    } label: {
      HomeActionIcon(symbol: "arrow.2.squarepath")
        // Not by its colour alone: it has no filled shape as the heart has.
        .fontWeight(isReposted ? .bold : nil)
        .foregroundStyle(
          isReposted ? AnyShapeStyle(.doneSign) : isRefused ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.secondary)
        )
        .plays(moment?.shown(on: post, isDone: isReposted))
    }
    .accessibilityLabel("Repost")
    .accessibilityHint(isRefused ? ProtectedMark.refusal : "")
    .accessibilityAddTraits(isReposted ? .isSelected : [])
    .accessibilityIdentifier("row.action.repost")
    .rowDialog(for: $asked, note: isRefused ? ProtectedMark.refusal : nil) { post in
      if writer?.activity.isReposted(post) == true {
        Button("Undo repost", role: .destructive) { Task { await writer?.undoRepost(of: post) } }
        if !isProtected {
          Button("Repost again") {
            $moment.play([.repostMoon], on: post)
            Task { await writer?.repost(post, again: true) }
          }
        }
      } else if !isRefused {
        Button("Repost") {
          $moment.play([.repostMoon], on: post)
          Task { await writer?.repost(post) }
        }
      }
      Button("Quote") { writer?.compose(at: .quote(of: post)) }
    }
  }
}

extension View {
  /// A dialog at a row's button. It keeps the post it was opened for: the row's cell may draw another one by the time
  /// it is answered. `note` stands over its buttons.
  func rowDialog(
    for post: Binding<EventID?>, note: String? = nil, @ViewBuilder actions: @escaping (EventID) -> some View
  ) -> some View {
    confirmationDialog(
      "Post", isPresented: Binding(get: { post.wrappedValue != nil }, set: { if !$0 { post.wrappedValue = nil } }),
      titleVisibility: .hidden, presenting: post.wrappedValue, actions: actions
    ) { _ in
      if let note { Text(verbatim: note) }
    }
  }
}

/// The heart: a tap fills it, a second one takes the reaction back.
private struct HomeReactButton: View {
  let post: EventID
  let writer: AccountWriter?
  /// Counts the taps, not the reactions: a cell that takes over another post must not tick or bounce.
  @State private var taps = 0
  @State private var moment: PostMoment?

  var body: some View {
    let isReacted = writer?.activity.isReacted(post) ?? false
    Button {
      ButtonKind.sign.feel()
      guard !RowPress.wasLong else { return }
      if writer?.canWrite == true {
        taps += 1
        $moment.play(isReacted ? [] : [.heartPlanet, .heartMoon], on: post)
      }
      Task { await writer?.toggleReaction(to: post) }
    } label: {
      HomeActionIcon(symbol: isReacted ? "heart.fill" : "heart")
        .foregroundStyle(isReacted ? AnyShapeStyle(.likeSign) : AnyShapeStyle(.secondary))
        .symbolEffect(.bounce, value: taps)
        .plays(moment?.shown(on: post, isDone: isReacted))
    }
    .tapFeedback(taps)
    .accessibilityLabel("React")
    .accessibilityAddTraits(isReacted ? .isSelected : [])
    .accessibilityHint(isReacted ? Text("Takes your reaction back") : Text(verbatim: ""))
    .accessibilityIdentifier("row.action.react")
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
        NotSentChoices(post: post, writer: writer)
      }
      // Large text: one button opens the two.
      HStack(spacing: 0) {
        sign
        Spacer(minLength: 8)
        Button {
          asked = post
        } label: {
          Image(systemName: "ellipsis").frame(minWidth: Tap.usual.side, maxHeight: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Try again or discard")
        .accessibilityIdentifier("row.notSent.more")
        .rowDialog(for: $asked) { NotSentChoices(post: $0, writer: writer) }
      }
    }
    .font(.role(.detailStrong))
    .lineLimit(1)
    .buttonStyle(.quiet(.inLine))
  }

  private var sign: some View {
    Label("Not sent", systemImage: "exclamationmark.circle")
      .labelIconToTitleSpacing(Space.tight)
      .foregroundStyle(.errorText)
      .accessibilityIdentifier("row.notSent")
  }
}

/// What can be done with a post no relay took.
struct NotSentChoices: View {
  let post: EventID
  let writer: AccountWriter

  var body: some View {
    Button {
      guard !RowPress.wasLong else { return }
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
