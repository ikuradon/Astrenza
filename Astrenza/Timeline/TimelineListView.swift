import SwiftUI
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
        let frame = proxy.frame(in: .global)
        let top = frame.minY + proxy.safeAreaInsets.top
        return TimelineViewport(rulerY: top, minY: top, maxY: frame.maxY - proxy.safeAreaInsets.bottom)
      } action: { viewport in
        store.viewport = viewport
      }
      .overlay(alignment: .top) {
        // At-top policy (PROPOSED default): keep the anchor and show the count. Overlay only: no layout change.
        if store.newPostsCount > 0 {
          Button {
            store.acknowledgeNewPosts()
          } label: {
            Label("\(store.newPostsCount) new", systemImage: "arrow.up")
              .font(.footnote.weight(.semibold))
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
    case .collection: CollectionTimelineList(store: store)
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
