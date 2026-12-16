import TimelineSources

// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import SwiftUI

  /// Hosts the home timeline for the home replay, driven by `HomeReplayHarness`: the collection list on a
  /// `HomeTimelineSource`, as the Home tab shows it. Shown only when a debug build on the simulator is launched with
  /// `-AstrenzaHomeReplay <dir>` (`HomeReplayConfiguration`).
  struct HomeReplayScreen: View {
    @State private var harness: HomeReplayHarness

    init(configuration: HomeReplayConfiguration) {
      _harness = State(initialValue: HomeReplayHarness(configuration: configuration))
    }

    var body: some View {
      NavigationStack {
        Group {
          if let source = harness.source {
            CollectionTimelineList(source: source)
              .id(harness.generation)
              .onGeometryChange(for: TimelineViewport.self) { proxy in
                // As `TimelineListView`: the list's frame is the visible region, its top edge the ruler.
                let frame = proxy.frame(in: .global)
                return TimelineViewport(rulerY: frame.minY, minY: frame.minY, maxY: frame.maxY)
              } action: { [harness] viewport in
                harness.listViewport = viewport
              }
          } else {
            Color.clear
          }
        }
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
      }
      .background(WindowReader { [harness] window in harness.attach(to: window) })
      .overlay(alignment: .bottomLeading) {
        // Hidden accessibility element carrying the compact report JSON for the UI test.
        Text("probe")
          .font(.system(size: 2))
          .foregroundStyle(.clear)
          .frame(width: 2, height: 2)
          .allowsHitTesting(false)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Probe status")
          .accessibilityIdentifier("timeline.probe.status")
          .accessibilityValue(harness.status)
      }
    }
  }
#endif
