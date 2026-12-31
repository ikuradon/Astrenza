import SwiftUI
import TimelineSources

/// Fewer posts of the timeline in the Home tab, for a moment (docs/spec.md, "Timelines"): pushed over it, with the same
/// menu in its title. The model lives and runs with the tabs, as a pushed profile's does (`ProfileView`).
struct NarrowedTimelineView: View {
  let tabs: AccountTabsModel
  let narrowed: NarrowedTimeline
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    let model = narrowed.model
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
    .composesOverList(problem: model.problem, identifier: "narrowed")
    .toolbar { ToolbarItem(placement: .principal) { TimelineMenu(tabs: tabs, sort: narrowed.sort) } }
    .navigationTitle(narrowed.sort.title)
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { narrowed.model.appeared() }
    .onDisappear { narrowed.model.disappeared() }
    .onChange(of: scenePhase) { _, phase in narrowed.model.sceneChanged(background: phase == .background) }
  }
}
