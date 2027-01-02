import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The post a reply answers or a quote shows: its author and the start of its text, to be read and not tapped.
struct ComposerSubjectPost: View {
  let subject: ComposerModel.Subject
  /// The most lines of its text there may be.
  let room: Int
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  /// Fewer where they would leave no room to write: with a large text, and on a phone held sideways.
  private var lines: Int {
    if verticalSizeClass == .compact { return 1 }
    return min(room, dynamicTypeSize.isAccessibilitySize ? 2 : 5)
  }

  var body: some View {
    Group {
      switch subject {
      case .loading: PostMissingRow(missing: .loading)
      case .missing: PostMissingRow(missing: .notFound)
      case .post(let post):
        HStack(alignment: .top, spacing: 10) {
          // Read once: a profile that is not stored does not come.
          SheetAvatar(
            author: post.author, profile: post.profile ?? HomeProfile(name: nil, picture: nil), size: avatar)
          VStack(alignment: .leading, spacing: 4) {
            HomeNameLine(
              author: post.author, profile: post.profile, picturesReady: 0, createdAt: post.createdAt,
              isProtected: post.isProtected
            ) {}
            text(of: post).lineLimit(lines)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    // The links in its text would take a tap.
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
  }

  private func text(of post: HomePost) -> Text {
    if let warning = post.contentWarning {
      return Text(warning.isEmpty ? "Content warning" : "Content warning: \(warning)").foregroundStyle(.textSecondary)
    }
    if post.runs.isEmpty { return Text("A post without text").foregroundStyle(.textSecondary) }
    return HomeRichText.text(post.runs, names: post.mentionNames, style: .body, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
  }
}
