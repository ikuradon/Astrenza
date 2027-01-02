import AstrenzaDesign
import SwiftUI
import TimelineRows
import TimelineSources

/// The posts that quote a post (docs/spec.md, "The quotes of a post"), in a list like the search's.
struct PostQuotesView: View {
  let model: PostQuotesModel

  var body: some View {
    List {
      Group {
        ForEach(model.source.quotes, id: \.self) { id in
          if let post = model.source.post(id) {
            ListedPost(post: post, source: model.source, identifier: "quotes.post")
          }
        }
        TimelineEndRowContent(id: Self.end, end: model.end, narrowedTo: nil)
          .onAppear { model.endAppeared() }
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
      if model.source.quotes.isEmpty, !model.end.isLoading, model.problem == nil {
        ContentUnavailableView("No quotes found", systemImage: "quote.bubble")
          // A pull and the end row work through it.
          .allowsHitTesting(false)
          .accessibilityIdentifier("quotes.empty")
      }
    }
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Banner(problem, systemImage: "exclamationmark.triangle").overPage()
          .accessibilityIdentifier("quotes.problem")
      }
    }
    .listedPostActions(model.source)
    .navigationTitle("Quotes")
    .navigationBarTitleDisplayMode(.inline)
  }

  private static let end = TimelineRowID("quotes-end")
}
