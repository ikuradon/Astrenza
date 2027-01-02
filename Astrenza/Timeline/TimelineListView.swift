import AstrenzaDesign
import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// The timeline API the app uses. The implementation behind it is chosen by `implementation`; every
/// implementation renders `TimelineRowView` unchanged and keeps the `TimelineAnchor` contract.
struct TimelineListView: View {
  let store: TimelineStore
  var implementation: TimelineImplementation = .naive

  var body: some View {
    list
      .environment(\.timelineRowActivation, TimelineRowActivation { [store] id in store.activate(id) })
      .onGeometryChange(for: TimelineViewport.self) { proxy in
        // The list is laid out in the safe area (content scrolls under the bars), so its frame is the
        // visible region: the ruler is its top edge, just below the navigation bar. `safeAreaInsets`
        // here are the insets the scroll content extends into and must not be added again. The
        // harness cross-checks this against the navigation bar in the window.
        let frame = proxy.frame(in: .global)
        return TimelineViewport(rulerY: frame.minY, minY: frame.minY, maxY: frame.maxY)
      } action: { viewport in
        store.viewport = viewport
      }
      .overlay(alignment: .top) {
        // At-top policy (owner decision, plan 4.5 b): keep the anchor and show the count. Overlay only: no layout change.
        // The collection list has no count of its own here: its pill shows a source's unread posts, and this one has none.
        if implementation != .collection && store.newPostsCount > 0 {
          Button {
            store.acknowledgeNewPosts()
          } label: {
            Label("\(store.newPostsCount) new", systemImage: "arrow.up")
              .font(.role(.detailStrong))
              .padding(.horizontal, 12)
              .padding(.vertical, 6)
          }
          .buttonStyle(.borderedProminent)
          .padding(.top, 8)
          .accessibilityIdentifier("timeline.newPostsPill")
        }
      }
      .onAppear { store.start() }
      .onDisappear { store.stop() }
  }

  @ViewBuilder private var list: some View {
    switch implementation {
    case .naive: NaiveTimelineList(store: store)
    case .collection: CollectionTimelineList(source: store)
    case .swiftUI: SwiftUIScrollTimelineList(store: store)
    case .swiftUIList: SwiftUIListTimelineList(store: store)
    }
  }
}

/// Placeholder shown by implementations that are not built yet.
struct TimelineNotImplementedView: View {
  let name: String

  var body: some View {
    ContentUnavailableView(
      "\(name) not implemented", systemImage: "hammer",
      description: Text("This timeline implementation is part of the row-stability spike."))
  }
}
