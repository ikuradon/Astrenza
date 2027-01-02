import AstrenzaDesign
import HomeTimeline
import SwiftUI

/// "Compose button": whether the button for a new post floats, and where, or stands in the tab bar, and which tab makes
/// room for it there; and whether its fan opens from the edge of the screen too.
struct ComposeButtonSettingsView: View {
  @Bindable var preferences: AppPreferences
  @State private var isMoving = false

  var body: some View {
    Form {
      Section {
        Picker("Compose button", selection: $preferences.composePlace.isInBar) {
          Text("Floating").tag(false)
          Text("In the tab bar").tag(true)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .accessibilityIdentifier("settings.composePlace")
      } note: {
        if !preferences.composePlace.isInBar {
          VStack(alignment: .leading, spacing: Space.small) {
            Text(
              """
              It stands at the same place over every list, for every account on this device. Drag from it, up or to the \
              side, for photos, the camera and your drafts. Hold it, and they open as a menu.
              """)
            if preferences.isZen { ZenNote() }
          }
        }
      }
      if preferences.composePlace.isInBar { bar } else { move }
      Section {
        Toggle("Swipe in from the right edge", isOn: $preferences.composesFromEdge)
          .accessibilityIdentifier("settings.composeFromEdge")
      } note: {
        Text(
          """
          A swipe that begins at the right edge of a timeline, in the lower half of the screen, opens photos, the camera \
          and your drafts under your finger. Swipe posts from a little farther in then.
          """)
      }
    }
    .navigationTitle("Compose button")
    .navigationBarTitleDisplayMode(.inline)
    // Over the whole screen: a sheet and a page would take the finger that drags, to close or to go back.
    .fullScreenCover(isPresented: $isMoving) { ComposeSpotEditor(spot: $preferences.composePlace.spot) }
    .makesWay { isMoving = false }
  }

  private var move: some View {
    Section {
      Button("Move it", systemImage: "hand.draw") { isMoving = true }
        .accessibilityIdentifier("settings.composeMove")
    } note: {
      Text("Drag it to the left or the right edge of the screen, as high as you like.")
    }
  }

  private var bar: some View {
    Section {
      Picker("Place in the bar", selection: $preferences.composePlace.slot) {
        Text(LocalizedStringResource("bar.left", defaultValue: "Left", comment: "A place in the tab bar"))
          .tag(ComposePlace.Slot.left)
        Text(LocalizedStringResource("bar.middle", defaultValue: "Middle", comment: "A place in the tab bar"))
          .tag(ComposePlace.Slot.middle)
        Text(LocalizedStringResource("bar.right", defaultValue: "Right", comment: "A place in the tab bar"))
          .tag(ComposePlace.Slot.right)
      }
      .accessibilityIdentifier("settings.composeSlot")
      Picker("Makes room for it", selection: $preferences.composePlace.replaced) {
        ForEach(ComposePlace.replaceable, id: \.self) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("settings.composeReplaces")
    } note: {
      Text(
        """
        The bar has five places. The tab that makes room is the first entry in the menu of your picture, at the top \
        left of Home. Messages keep the floating button, for a new message.
        """)
    }
  }
}

/// "Move it": the button over some posts, to be dragged to an edge. What is chosen counts at once.
private struct ComposeSpotEditor: View {
  @Binding var spot: ComposeSpot
  /// How far the finger has moved it. It goes back by itself when something takes the finger away.
  @GestureState private var moved: CGSize?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var text

  var body: some View {
    NavigationStack {
      GeometryReader { page in
        // Seen only.
        SampleList().ignoresSafeArea(edges: .bottom).accessibilityHidden(true)
        button(in: page.size)
      }
      .navigationTitle("Compose button")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Put it back") { withAnimation(Motion.move.animation) { spot = ComposeSpot() } }
            .disabled(spot == ComposeSpot())
            .accessibilityIdentifier("compose.putBack")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("compose.moved")
        }
      }
    }
  }

  private func button(in page: CGSize) -> some View {
    let middle = middle(in: page, moved: moved ?? .zero)
    return Button(action: {}, label: { ComposeSign() })
      .buttonStyle(.main(.floating))
      // It can be moved.
      .overlay {
        Circle().strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [5, 4])).padding(-Space.small)
      }
      .highPriorityGesture(
        // Of the screen: its own place moves with the finger.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
          .updating($moved) { drag, moved, _ in moved = drag.translation }
          .onEnded { drag in
            spot = ComposeSpot(nearest: self.middle(in: page, moved: drag.translation), in: page, text: text)
          }
      )
      .accessibilityElement()
      .accessibilityLabel("Compose button")
      .accessibilityValue(place)
      .accessibilityActions {
        if spot.height > 0 { Button("Move up") { move(to: spot.edge, spot.height - Self.step) } }
        if spot.height < 1 { Button("Move down") { move(to: spot.edge, spot.height + Self.step) } }
        Button(spot.edge == .left ? "Move to the right edge" : "Move to the left edge") {
          move(to: spot.edge.other, spot.height)
        }
      }
      .accessibilityIdentifier("compose.spot")
      .position(middle)
      // At the finger at once, and from there to its edge.
      .animation(moved == nil ? Motion.move.animation : nil, value: middle)
  }

  /// Under the finger, but never beyond what lies between the bars.
  private func middle(in page: CGSize, moved: CGSize) -> CGPoint {
    let (button, half) = (spot.frame(in: page, text: text), ComposeButton.size / 2)
    return CGPoint(
      x: min(max(button.midX + moved.width, half), max(page.width - half, half)),
      y: min(max(button.midY + moved.height, half), max(page.height - half, half)))
  }

  /// By how much an action moves it.
  private static let step = 0.2

  private func move(to edge: ComposeSpot.Edge, _ height: Double) {
    spot = ComposeSpot(edge: edge, height: height)
    AccessibilityNotification.Announcement(AttributedString(localized: place)).post()
  }

  private var place: LocalizedStringResource {
    let percent = Int((spot.height * 100).rounded())
    return spot.edge == .left
      ? "At the left edge, \(percent) percent of the way down" : "At the right edge, \(percent) percent of the way down"
  }
}

/// Posts from the top of the screen to its bottom. Nothing in them takes a tap.
private struct SampleList: View {
  @State private var posts = SamplePosts.make(now: Int64(Date.now.timeIntervalSince1970))

  var body: some View {
    let look = AppPreferences.shared.rows
    Color.clear
      .overlay(alignment: .top) {
        VStack(spacing: 0) {
          ForEach(0..<4, id: \.self) { _ in
            ForEach(posts) { post in
              HomePostRowContent(post: post).listedPostPadding(of: post, look)
              Divider()
            }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .clipped()
      .environment(\.rowLook, look)
      .allowsHitTesting(false)
  }
}
