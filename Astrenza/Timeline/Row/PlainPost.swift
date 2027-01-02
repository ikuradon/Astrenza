import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

extension View {
  /// Home's lists, and they alone, follow "Nothing but text" ("The far side of the moon").
  func looksLikeHome() -> some View { modifier(LooksLikeHome(farSide: .shared)) }
}

private struct LooksLikeHome: ViewModifier {
  let farSide: FarSide

  func body(content: Content) -> some View {
    let isPlain = farSide.isPlain
    content.transformEnvironment(\.rowLook) { if isPlain { $0 = $0.plain } }
  }
}

/// A row of Home as plain text (docs/spec.md, "The far side of the moon"): who wrote it and when on one line, the text,
/// and a line in words for everything else that is in it. What a tap opens, a long press and a swipe do stays as it is.
///
/// A line that says what arrives late has a fixed height, as the boxes it stands for have.
struct PlainPost: View {
  let post: HomePost
  @Environment(\.rowLook) private var look
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    VStack(alignment: .leading, spacing: look.partSpacing) {
      if post.mute.isOneLine {
        PlainLine(Text(post.mute.reason.text), ending: Text("Show"), identifier: "row.muted") {
          actions.perform(.revealPost(post.id))
        }
      } else if case .repost(_, _, let target) = post.body {
        PlainLine(Text("\(PlainHead.name(of: post, size)) reposted"), identifier: "row.repost.strip") {
          actions.openAuthor(post.author)
        }
        // All of it is about them, as the tap is. What is lifted is round: its ends need room beside the words.
        .padding(.horizontal, Space.small)
        .pressed(.person(PressedPerson(key: post.author, profile: post.profile, second: post.createdAt)))
        .padding(.horizontal, -Space.small)
        if let target {
          PlainBlock(post: target, row: post.id).environment(\.repostMoment, post.repostMoment)
        } else {
          PlainCard(post: post)
        }
      } else {
        PlainBlock(post: post, row: post.id)
      }
    }
    .opacity(post.mute == .dimmed ? 0.35 : 1)
    .tint(.primary)
    .labelStyle(.titleOnly)
  }
}

private struct PlainBlock: View {
  let post: HomePost
  let row: EventID
  @Environment(\.rowLook) private var look
  @Environment(\.postLines) private var lines
  @Environment(\.replyingTo) private var replyingTo
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    VStack(alignment: .leading, spacing: look.partSpacing) {
      PlainHead(post: post).spokenMenu(of: post, in: row)
      if let answered = post.answered, replyingTo != .hidden {
        PlainLine(whom(answered), identifier: "row.replyingTo") { actions.openNote(answered.opens) }
      }
      if post.isCovered {
        PlainLine(warning, lines: 3, ending: Text("Show"), identifier: "row.reveal") {
          actions.perform(.revealPost(row))
        }
      } else {
        content
      }
    }
    .background {
      HomeOpensNote(name: post.name, hasText: post.hasWords && !post.isCovered).spokenMenu(of: post, in: row)
    }
  }

  @ViewBuilder private var content: some View {
    if post.contentWarning != nil { warning.font(.role(.detail)).foregroundStyle(.textSecondary) }
    if post.hasWords {
      HomePostText(post: post, length: .folded(lines: lines), font: .role(.postText))
        .accessibilityIdentifier("row.text")
        .spokenMenu(of: post, in: row)
    }
    if case .media(let media) = post.body, let viewer = MediaViewerItem(media: media, tapped: 0) {
      PlainLine(Self.words(for: media), lines: 3, identifier: "row.media") { actions.openMedia(viewer.knowing(post)) }
    }
    if post.quote != nil { PlainCard(post: post) }
  }

  private var warning: Text {
    let words = post.contentWarning ?? ""
    return words.isEmpty ? Text("Content warning") : Text("Content warning: \(words)")
  }

  private func whom(_ answered: HomeAnswered) -> Text {
    guard let author = answered.author else { return Text("Replying to a post") }
    return Text("Replying to \(answered.name ?? HomeKeyLabel.short(author))")
  }

  private static func words(for media: [HomeMedia]) -> Text {
    guard media.count > 1 else {
      guard let only = media.first, !only.isVideo, let alt = only.alt else {
        return Text(verbatim: media.first?.spokenLabel ?? "")
      }
      return Text("Picture: \(alt)")
    }
    return media.contains(where: \.isVideo)
      ? Text("\(media.count) pictures and videos") : Text("\(media.count) pictures")
  }
}

/// Who wrote a post and when, on one line, and "Not sent" after it.
private struct PlainHead: View {
  let post: HomePost
  @State private var asked: EventID?
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.nameLineHeight
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    HStack(spacing: Space.small) {
      Button {
        actions.openAuthor(post.author)
      } label: {
        HStack(spacing: Space.tight) {
          Text(verbatim: Self.name(of: post, size)).font(.role(.rowName)).lineLimit(1)
          Text(verbatim: "·").foregroundStyle(.textSecondary).accessibilityHidden(true)
          HomeRowTime(createdAt: post.createdAt, alignment: .leading, isBesideName: true)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("row.name")
      if let writer, writer.isUnsent(post) {
        Button {
          asked = post.id
        } label: {
          Text("Not sent").underline().lineLimit(1).grows(to: .overlay).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.role(.detailStrong))
        .layoutPriority(1)
        .accessibilityHint("Try again or discard")
        .accessibilityIdentifier("row.notSent")
        .rowDialog(for: $asked) { NotSentChoices(post: $0, writer: writer) }
      }
    }
    .frame(height: height)
  }

  /// Custom emoji stand in it as they were written.
  static func name(of post: HomePost, _ size: DynamicTypeSize) -> String {
    post.profile?.name ?? HomeKeyLabel.fitting(post.author, size)
  }
}

/// The post that a post quotes, or the one of a repost that is not here yet: whose it is and one line of it, or why it
/// does not show. Of a muted one it says only that, at once when the mute comes while the row is on the screen.
struct PlainCard: View {
  let post: HomePost
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let content = HomeNoteCardContent.card(of: post, display: .shared)
    let waits = content?.load != nil
    let press = Self.opens(post).map { name in
      {
        if waits, let content {
          HomeNoteCardContent.tapLoad(content, actions: actions)
        } else {
          actions.openNote(name)
        }
      }
    }
    PlainLine(
      words(by: content?.title), ending: waits ? Text("Load post") : nil, identifier: "row.quote", press: press)
  }

  /// What a tap on it opens; nil while it is muted.
  static func opens(_ post: HomePost) -> PostName? {
    post.card?.isMuted == true ? nil : post.card?.name ?? post.quote
  }

  private func words(by name: String?) -> Text {
    let line = post.card?.line(size, drawsEmoji: false) ?? Text("Loading post")
    guard let name, post.quote != nil, post.card?.isMuted != true else { return line }
    return Text("Quotes \(name): \(line)")
  }
}

/// One line that is a button, with what it does at its end where the words alone do not say it.
private struct PlainLine: View {
  let words: Text
  let lines: Int
  let ending: Text?
  let identifier: String
  let press: (() -> Void)?
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.repostStripHeight

  /// `lines`: of words that never change. One line has the same height whatever it says. Without a `press` it is no
  /// button, and a tap there is one on the post.
  init(_ words: Text, lines: Int = 1, ending: Text? = nil, identifier: String, press: (() -> Void)?) {
    (self.words, self.lines, self.ending, self.identifier, self.press) = (words, lines, ending, identifier, press)
  }

  var body: some View {
    if let press {
      // `Tap.least` high, with the room above it and below.
      Button(action: press) { line.contentShape(Rectangle().inset(by: -Space.tight)) }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    } else {
      line.allowsHitTesting(false).accessibilityIdentifier(identifier)
    }
  }

  private var line: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.small) {
      words.lineLimit(lines).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      if let ending { ending.underline().lineLimit(1).fixedSize() }
    }
    .font(.role(.detail))
    .foregroundStyle(.textSecondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: lines == 1 ? height : nil)
  }
}
