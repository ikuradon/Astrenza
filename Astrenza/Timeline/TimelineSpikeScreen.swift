import SwiftUI
import TimelineSpikeKit
import UIKit

/// Hosts one timeline implementation for the row-stability spike, driven by `TimelineSpikeHarness`.
/// Shown only when the app is launched with `-TimelineSpike YES` (see `TimelineSpikeConfiguration`).
struct TimelineSpikeScreen: View {
  @State private var harness: TimelineSpikeHarness
  @Environment(\.scenePhase) private var scenePhase

  init(configuration: TimelineSpikeConfiguration) {
    _harness = State(initialValue: TimelineSpikeHarness(configuration: configuration))
  }

  var body: some View {
    NavigationStack {
      Group {
        if let store = harness.store {
          TimelineListView(store: store, implementation: harness.configuration.implementation)
            .dynamicTypeSize(harness.dynamicTypeSize)
            .id(harness.generation)
        } else {
          Color.clear
        }
      }
      .navigationTitle("Timeline")
      .navigationBarTitleDisplayMode(.inline)
    }
    .background(WindowReader { [harness] window in harness.attach(to: window) })
    .overlay(alignment: .bottomLeading) { SpikeStatusElement(harness: harness) }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { harness.persistReadingPosition() }
    }
  }
}

/// Hidden accessibility element carrying the compact report JSON for UI tests.
private struct SpikeStatusElement: View {
  let harness: TimelineSpikeHarness

  var body: some View {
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

/// Reports the window the screen is in.
private struct WindowReader: UIViewRepresentable {
  let onWindow: @MainActor (UIWindow) -> Void

  func makeUIView(context: Context) -> WindowReaderView {
    WindowReaderView(onWindow: onWindow)
  }

  func updateUIView(_ view: WindowReaderView, context: Context) {}
}

private final class WindowReaderView: UIView {
  private let onWindow: @MainActor (UIWindow) -> Void

  init(onWindow: @escaping @MainActor (UIWindow) -> Void) {
    self.onWindow = onWindow
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if let window { onWindow(window) }
  }
}
