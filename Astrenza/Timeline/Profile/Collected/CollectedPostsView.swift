import AstrenzaDesign
import SwiftUI
import TimelineRows
import TimelineSources

/// The posts the account bookmarked, or those it reacted to (docs/spec.md, "Profile"), in a list like the search's.
struct CollectedPostsView: View {
  let model: CollectedPostsModel

  private var isBookmarks: Bool { model.collection == .bookmarks }
  private var name: String { isBookmarks ? "bookmarks" : "reactions" }

  var body: some View {
    List {
      Group {
        ForEach(model.source.posts, id: \.self) { id in
          if let post = model.source.post(id) {
            ListedPost(post: post, source: model.source, identifier: "\(name).post")
          }
        }
        TimelineEndRowContent(id: Self.end, end: model.end, narrowedTo: nil)
          .onAppear { model.endAppeared() }
          .onDisappear { model.endDisappeared() }
        // Below everything: a line that comes or goes moves no post.
        remarks
      }
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
    }
    .listStyle(.plain)
    .environment(\.defaultMinListRowHeight, 0)
    .environment(\.timelineGapAction, TimelineGapAction { [model] _ in model.loadOlder() })
    .environment(\.firstPosts, model.pulls.first)
    .refreshesOnPull(telling: model.pulls.relays) { await model.pull() }
    .saysWhatPullsBrought(model.pulls)
    .takesBarAway()
    .onScrollPhaseChange { _, phase in
      if phase == .interacting { model.moved() }
      model.source.moving(in: phase)
    }
    .overlay {
      if model.source.posts.isEmpty, !model.end.isLoading, model.problem == nil {
        nothing
          // A pull and the end row work through it.
          .allowsHitTesting(false)
          .accessibilityIdentifier("\(name).empty")
      }
    }
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Banner(problem, systemImage: "exclamationmark.triangle").overPage()
          .accessibilityIdentifier("\(name).problem")
      }
    }
    .listedPostActions(model.source)
    .navigationTitle(isBookmarks ? "Bookmarks" : "Reactions")
    .navigationBarTitleDisplayMode(.inline)
  }

  @ViewBuilder private var nothing: some View {
    if isBookmarks {
      ContentUnavailableView(
        "No bookmarks found", systemImage: "bookmark",
        description: Text("Bookmark a post in its menu to find it again here. Everybody can see your bookmarks.")
          .foregroundStyle(.textSecondary))
    } else {
      ContentUnavailableView("No reactions found", systemImage: "heart")
    }
  }

  @ViewBuilder private var remarks: some View {
    VStack(alignment: .leading, spacing: 8) {
      if isBookmarks, !model.source.posts.isEmpty { Text("Everybody can see your bookmarks.") }
      if model.source.hidesSome { Text("Private bookmarks from other apps are not shown.") }
      if model.source.notShown > 0 {
        Text("\(model.source.notShown) posts are not shown: no relay had them, or Astrenza cannot draw them.")
      }
    }
    .font(.role(.detail))
    .foregroundStyle(.textSecondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.bottom, 16)
    .accessibilityIdentifier("\(name).remarks")
  }

  private static let end = TimelineRowID("collected-end")
}
