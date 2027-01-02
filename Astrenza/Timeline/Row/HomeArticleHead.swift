import AstrenzaDesign
import HomeTimeline
import SwiftUI

/// What stands above the summary of an article (NIP-23): that it is one, which its text alone does not say, and its
/// title. Its own text is not drawn anywhere (docs/spec.md, "A post in a list").
struct HomeArticleHead: View {
  let article: HomeArticle
  /// On its page: larger, and the whole title.
  let isOpened: Bool
  let font: Font

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Label("Article", systemImage: "doc.text")
        .font(.role(.note))
        .foregroundStyle(.textSecondary)
        .lineLimit(1)
        .accessibilityIdentifier("row.article")
      if let title = article.title {
        Text(verbatim: title)
          .font(isOpened ? .title2.bold() : font.bold())
          .lineLimit(isOpened ? nil : TimelineLayoutPolicy.articleTitleLineLimit)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(isOpened ? .isHeader : [])
          .accessibilityIdentifier("row.article.title")
      }
    }
  }
}
