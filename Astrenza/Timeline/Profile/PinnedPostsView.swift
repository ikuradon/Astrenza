import AstrenzaDesign
import SwiftUI
import TimelineSources

/// The other pinned posts of a profile (docs/spec.md, "Profile"), in a list like the search's.
struct PinnedPostsView: View {
  let model: PinnedPostsModel

  var body: some View {
    List {
      ForEach(model.source.pins, id: \.self) { id in
        if let post = model.source.post(id) { ListedPost(post: post, source: model.source, identifier: "pins.post") }
      }
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
    }
    .listStyle(.plain)
    .takesBarAway()
    .environment(\.defaultMinListRowHeight, 0)
    .onScrollPhaseChange { _, phase in model.source.moving(in: phase) }
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Banner(problem, systemImage: "exclamationmark.triangle").overPage()
          .accessibilityIdentifier("pins.problem")
      }
    }
    .listedPostActions(model.source)
    .navigationTitle(
      String(
        localized: "pins.title", defaultValue: "Pinned", comment: "The title of the list of the other pinned posts")
    )
    .navigationBarTitleDisplayMode(.inline)
  }
}
