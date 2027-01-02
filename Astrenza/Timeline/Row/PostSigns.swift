import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// What the buttons under a post tell of it, before its time where the look has none (docs/spec.md, "A post in a list"):
/// that the account reposted it and reacted to it, how many relays took it while it is sent, or that none did. A view of
/// its own, since nothing else in the lines follows the account. All of it may come late: it takes its room from the
/// name, in a line of a fixed height.
struct PostSigns: View {
  let post: HomePost
  @Environment(\.accountWriter) private var writer
  @Environment(\.rowLook) private var look

  /// The ring's: as high as the line of a name has room for.
  private static let ring: CGFloat = 20

  var body: some View {
    if look.buttons == .hidden, let writer {
      if writer.isUnsent(post) {
        // Its place alone: a button within the one that opens the author would get no tap (`PostNotSentButton`).
        NotSentSign()
          .opacity(0)
          .accessibilityHidden(true)
          .anchorPreference(key: NotSentPlace.self, value: .bounds) { $0 }
      } else {
        HStack(spacing: Space.tight) {
          if let delivery = writer.deliveries.posts[post.id], delivery.stage != .ended {
            RelayRing(delivery: delivery, size: Self.ring)
              .id(post.id)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel(Text("\(delivery.taken) of \(delivery.relays.count) relays"))
              .accessibilityIdentifier("row.sign.sending")
          }
          // As their buttons: the one without a filled shape is bold.
          if writer.activity.isReposted(post.id) {
            Image(systemName: "arrow.2.squarepath").fontWeight(.bold).foregroundStyle(.doneSign)
              .accessibilityLabel("You reposted this post")
              .accessibilityIdentifier("row.sign.repost")
          }
          if writer.activity.isReacted(post.id) {
            Image(systemName: "heart.fill").foregroundStyle(.likeSign)
              .accessibilityLabel("You reacted to this post")
              .accessibilityIdentifier("row.sign.react")
          }
        }
        .font(.role(.detail))
        // As the time beside them.
        .grows(to: .overlay)
        .layoutPriority(1)
      }
    }
  }
}

/// Where `PostSigns` keeps the place of "Not sent".
struct NotSentPlace: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// "Not sent" in that place, over the names: a tap asks whether to send the post again or to give it up, as the two
/// buttons under it do in the other look.
struct PostNotSentButton: View {
  let post: HomePost
  let place: Anchor<CGRect>?
  @State private var asked: EventID?
  @Environment(\.accountWriter) private var writer

  var body: some View {
    if let place, let writer {
      GeometryReader { lines in
        let sign = lines[place]
        Button {
          asked = post.id
        } label: {
          NotSentSign()
            .frame(width: sign.width + 2 * Space.tight, height: max(sign.height, Tap.least.side))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Try again or discard")
        .accessibilityIdentifier("row.notSent")
        .rowDialog(for: $asked) { NotSentChoices(post: $0, writer: writer) }
        .position(x: sign.midX, y: sign.midY)
      }
    }
  }
}

/// With large letters the sign alone: the words would leave nothing of the name.
private struct NotSentSign: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    Group {
      if dynamicTypeSize < .xxxLarge {
        Label("Not sent", systemImage: "exclamationmark.circle").labelIconToTitleSpacing(Space.tight)
      } else {
        Image(systemName: "exclamationmark.circle").accessibilityLabel("Not sent")
      }
    }
    .font(.role(.detailStrong))
    .foregroundStyle(.errorText)
    .fixedSize()
    .grows(to: .overlay)
    .layoutPriority(1)
  }
}

extension AccountWriter {
  /// Nobody took it yet, and nobody will by itself. Only the account's own posts can be: a row with another's does not
  /// follow the list of them.
  func isUnsent(_ post: HomePost) -> Bool { post.author == account && unsent[post.id] != nil }
}

extension View {
  /// What the menu of a post without buttons has, as actions of this part of it: VoiceOver has nothing under the post to
  /// go to then. For the parts that are read to tell whose post it is and what it says.
  func spokenMenu(of post: HomePost, in row: EventID) -> some View {
    modifier(SpokenPostMenu(post: post, row: row))
  }
}

private struct SpokenPostMenu: ViewModifier {
  let post: HomePost
  let row: EventID
  @Environment(\.accountWriter) private var writer
  @Environment(\.rowLook) private var look
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.repostMoment) private var repostMoment
  /// The entries follow all the account does: only for who hears them.
  @Environment(\.accessibilityEnabled) private var isHeard

  func body(content: Content) -> some View {
    if look.buttons == .hidden, isHeard, let writer {
      let menu = PostMenu(
        post: post, row: row, repostMoment: repostMoment, writer: writer,
        open: { [actions] in actions.openNote($0) }, perform: actions.perform)
      content.accessibilityActions {
        ForEach(Array(menu.spoken.enumerated()), id: \.offset) { _, entry in
          Button(entry.title) { entry.perform() }
        }
      }
    } else {
      content
    }
  }
}

extension PostMenu {
  /// All of `alone` one after another: an action has none below it, so an entry of a submenu brings that one's name.
  var spoken: [PostMenuItem] {
    alone.joined().flatMap { entry in
      guard !entry.children.isEmpty else { return [entry] }
      return entry.children.map { child in
        PostMenuItem(title: "\(entry.title), \(child.title)", symbol: child.symbol, refusal: child.refusal) {
          child.perform()
        }
      }
    }
    .filter { $0.refusal == nil }
  }
}
