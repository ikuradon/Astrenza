import AstrenzaDesign
import HomeTimeline
import SwiftUI
import TimelineSources
import UIKit

/// A post's text (docs/spec.md, "A post in a list"): a tap on a link opens its page, on a person their profile, on a
/// referenced note that note, on a hashtag its list, and anywhere else the post itself. `length` is the one place that
/// says how much of the text shows.
///
/// Whether the text folds is known in the first measure and depends only on the text, the width and the Dynamic Type
/// size, so a row never changes its height because of it.
struct HomePostText: View {
  /// How much of a text shows, in lines.
  enum Length: Equatable {
    /// The opened post of a detail: all of it, and only its links take a tap.
    case full
    /// Past `lines`, the text ends there and "Read more" follows on a line of its own.
    case folded(lines: Int)
    /// Past `lines`, the text ends there with an ellipsis (a quote card).
    case cut(lines: Int)
    /// As `cut`, and earlier where the height it is offered ends (`HomeTextAroundQuote`).
    case fitting(lines: Int)
  }

  let post: HomePost
  /// The part of the text it draws, where a quote card stands between two; `nil`: all of it.
  var stretch: [HomeTextRun]?
  var length = Length.folded(lines: TimelineLayoutPolicy.postLineLimit)
  var style = UIFont.TextStyle.body
  var font = Font.body
  @ScaledMetric(relativeTo: .subheadline) private var moreHeight = TimelineLayoutPolicy.readMoreHeight
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look

  var body: some View {
    if length == .full {
      // The opened post: there is nothing to open but its links.
      shown
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, actions.opensLinks)
    } else {
      opening
    }
  }

  /// A link inside a button's text takes its own taps; the button gets every other one, also beside short lines.
  private var opening: some View {
    Button {
      actions.openNote(post.name)
    } label: {
      shown
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .environment(\.openURL, actions.opensLinks)
    // VoiceOver reads the text as one button, so its links are actions of that button.
    .accessibilityActions {
      ForEach(Array(links.enumerated()), id: \.offset) { _, link in
        Button("Open \(link.label)") { actions.follow(link.target) }
      }
    }
  }

  private var links: [(label: String, target: HomeTextLink)] {
    post.runs.compactMap { run in
      guard let target = HomeTextLink.url(of: run).flatMap(HomeTextLink.init) else { return nil }
      return (HomeRichText.label(run, names: post.mentionNames), target)
    }
  }

  @ViewBuilder private var shown: some View {
    if let article = post.article {
      VStack(alignment: .leading, spacing: 4) {
        HomeArticleHead(article: article, isOpened: length == .full, font: font)
        if !post.runs.isEmpty { words }
      }
    } else {
      words
    }
  }

  @ViewBuilder private var words: some View {
    switch length {
    case .full:
      text.fixedSize(horizontal: false, vertical: true)
    case .cut(let lines):
      text.lineLimit(lines).fixedSize(horizontal: false, vertical: true)
    case .fitting(let lines):
      text.lineLimit(lines)
    case .folded(let lines):
      HomeFoldLayout {
        text.lineLimit(lines)
        // Never drawn: with one line more than the fold it says whether there is one, whatever the length of the text.
        text.lineLimit(lines + 1).hidden().accessibilityHidden(true)
        ViewThatFits(in: .vertical) {
          Text("Read more")
            .underline(look.isPlain)
            .font(.role(.rowText))
            .foregroundStyle(.tint)
            .frame(height: moreHeight, alignment: .bottomLeading)
          Color.clear.frame(height: 0)
        }
      }
    }
  }

  private var text: Text {
    // In mobile data mode the avatar's load button loads the text's emoji too: the emoji are glyphs inside one `Text`,
    // which has no per-glyph button, and a visible one beside it would need room the row does not reserve.
    let display = ResolverDisplay.shared
    return HomeRichText.text(
      stretch ?? post.runs, names: post.mentionNames, style: style, size: dynamicTypeSize, isPlain: look.isPlain
    ) { display.image($0, .emoji) }
    .font(font)
  }
}

extension EnvironmentValues {
  /// How many lines of a post's text show before it folds.
  @Entry var postLines = TimelineLayoutPolicy.postLineLimit
}

extension TimelineRowActions {
  @MainActor func follow(_ link: HomeTextLink) {
    switch link {
    case .web(let page): openWeb(page)
    case .author(let key): openAuthor(key)
    case .note(let post, let hints): openNote(post, hints: hints)
    case .hashtag(let hashtag): openHashtag(hashtag)
    }
  }

  /// For a text of `HomeRichText`. An address that is none of `HomeTextLink` opens nothing.
  @MainActor var opensLinks: OpenURLAction {
    OpenURLAction { url in
      guard let link = HomeTextLink(url) else { return .discarded }
      follow(link)
      return .handled
    }
  }
}

/// A text, the same text with one line more (measured, never drawn), and "Read more": when the second is taller, the
/// text is longer than its limit and "Read more" follows it; else "Read more" is offered no height and draws nothing.
private struct HomeFoldLayout: Layout {
  private struct Sizes {
    let text: CGSize
    let more: CGSize
  }

  private func sizes(_ width: CGFloat?, _ subviews: Subviews) -> Sizes {
    let proposal = ProposedViewSize(width: width, height: nil)
    let text = subviews[0].sizeThatFits(proposal)
    let folds = subviews[1].sizeThatFits(proposal).height > text.height + 0.5
    let more = subviews[2].sizeThatFits(ProposedViewSize(width: width, height: folds ? .infinity : 0))
    return Sizes(text: text, more: more)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = sizes(proposal.width, subviews)
    return CGSize(width: max(sizes.text.width, sizes.more.width), height: sizes.text.height + sizes.more.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let sizes = sizes(proposal.width, subviews)
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(sizes.text))
    subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(sizes.text))
    subviews[2].place(
      at: CGPoint(x: bounds.minX, y: bounds.minY + sizes.text.height),
      proposal: ProposedViewSize(width: bounds.width, height: sizes.more.height))
  }
}
