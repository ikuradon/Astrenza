import SwiftUI
import TimelineSources

/// Fewer posts of the timeline in the Home tab, for a moment (docs/spec.md, "Timelines"): pushed over it, with the same
/// menu in its title. The model lives and runs with the tabs, as a pushed profile's does (`ProfileView`).
struct NarrowedTimelineView: View {
  let tabs: AccountTabsModel
  let narrowed: NarrowedTimeline

  var body: some View {
    BesideHome(model: narrowed.model, identifier: "narrowed")
      .toolbar { ToolbarItem(placement: .principal) { TimelineMenu(tabs: tabs, sort: narrowed.sort) } }
      .navigationTitle(narrowed.sort.title)
      .navigationBarTitleDisplayMode(.inline)
  }
}

/// A list beside the one in the Home tab, pushed for a moment (`HomeNarrowedFrom`).
struct BesideHome: View {
  let model: HomeTimelineModel
  let identifier: String
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Group {
      if let source = model.source {
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
          .overlay {
            if let condition = model.timeline?.condition { NothingFits(source: source, condition: condition) }
          }
      } else if model.problem == nil {
        OpeningPosts()
      } else {
        Color.clear
      }
    }
    .looksLikeHome()
    .composesOverList(problem: model.problem, identifier: identifier)
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
    .onChange(of: scenePhase) { _, phase in model.sceneChanged(background: phase == .background) }
  }
}
