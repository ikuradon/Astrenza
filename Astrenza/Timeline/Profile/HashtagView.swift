import SwiftUI
import SyncCore
import TimelineSources

/// A hashtag's list (docs/spec.md, "Search and hashtags"), the posts of anyone that have it. The model lives and runs
/// with the tabs, as a pushed profile's does (`ProfileView`).
struct HashtagView: View {
  let model: ProfileTimelineModel
  let hashtag: String
  let timelines: TimelinesModel

  var body: some View {
    Group {
      if let source = model.shown {
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
          .overlay {
            if isEmpty(source) {
              ContentUnavailableView("No post found with \(title)", systemImage: "number")
                // A pull and the end row work through it.
                .allowsHitTesting(false)
                .accessibilityIdentifier("hashtag.empty")
            }
          }
      } else {
        ProgressView()
      }
    }
    .overlay(alignment: .bottom) {
      if let problem = model.problem { ListProblemLabel(problem).accessibilityIdentifier("hashtag.problem") }
    }
    .navigationTitle(Text(verbatim: title))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        let isTimeline = timelines.shows(.hashtag(hashtag))
        Menu("More", systemImage: "ellipsis") {
          Button(
            isTimeline ? "This is in timelines" : "Add to timelines", systemImage: "rectangle.stack.badge.plus"
          ) { timelines.addAndAnnounce(.hashtag(hashtag)) }
          .disabled(isTimeline)
          .accessibilityIdentifier("hashtag.addTimeline")
        }
        .accessibilityIdentifier("hashtag.menu")
      }
    }
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }

  private var title: String { NotSentSection.line("#\(hashtag)") }

  /// No post, and no relay has an older one: until then the end row says what is going on.
  private func isEmpty(_ source: HomeTimelineSource) -> Bool {
    guard source.rows.count == 1, case .end(let end) = source.rows.first?.content else { return false }
    return end == .exhausted
  }
}
