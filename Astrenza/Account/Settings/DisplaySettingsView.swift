import AstrenzaDesign
import SwiftUI
import UIKit

/// "Display": how the app and its posts look. The posts on top show every choice at once, and stay there while the rest
/// scrolls.
struct DisplaySettingsView: View {
  @Bindable var preferences: AppPreferences
  /// Where the finger holds the slider: only the posts on top follow it. The page would move under the finger.
  @State private var held: DynamicTypeSize?

  var body: some View {
    Form {
      Section {
        Picker("Appearance", selection: $preferences.appearance) {
          Text(
            LocalizedStringResource(
              "appearance.system", defaultValue: "System", comment: "The app is light or dark as iOS is")
          ).tag(Appearance.system)
          Text("Light").tag(Appearance.light)
          Text("Dark").tag(Appearance.dark)
        }
        .accessibilityIdentifier("settings.appearance")
        Picker("Profile pictures", selection: $preferences.avatars) {
          Text(
            LocalizedStringResource("avatars.round", defaultValue: "Round", comment: "The outline of people's pictures")
          )
          .tag(AvatarForm.round)
          Text(
            LocalizedStringResource("avatars.rounded", defaultValue: "Rounded", comment: "Squares with round corners")
          ).tag(AvatarForm.rounded)
          Text(
            LocalizedStringResource(
              "avatars.square", defaultValue: "Square", comment: "The outline of people's pictures")
          )
          .tag(AvatarForm.square)
        }
        .accessibilityIdentifier("settings.avatars")
      }
      // Before the accent, or the slider would come below the end of the screen when its switch is turned off.
      TextSizeSection(size: $preferences.textSize, held: $held)
      AccentSection(accent: $preferences.accent)
      postsSection
      Section {
        Toggle("Show people as planets", isOn: $preferences.masksPeople)
          .accessibilityIdentifier("settings.masksPeople")
      } note: {
        Text(
          """
          Everybody gets a planet and its name in place of their own, always the same ones. Their profile says who they \
          are. What people write and the pictures they post stay as they are. Messages, zaps, mutes, notifications and \
          the page where you write a post show real names.
          """)
      }
      Section {
        Toggle("Always open content warnings", isOn: $preferences.opensWarnings)
          .accessibilityIdentifier("settings.opensWarnings")
      } note: {
        Text(
          """
          Text and pictures show at once, with the warning above them. Posts already in a list stay as they are.
          """)
      }
      Section {
        Picker("Date format", selection: $preferences.absoluteTimes) {
          Text("Relative").tag(false)
          Text("Absolute").tag(true)
        }
        .accessibilityIdentifier("settings.dateFormat")
      } note: {
        Text(
          """
          Relative says how old a post is, and after a week its date. Absolute says when it was written: the time, and \
          the date when that was not today.
          """)
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) { SamplePosts(look: preferences.rows, size: held) }
    .navigationTitle("Display")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var postsSection: some View {
    Section {
      Picker("Spacing", selection: $preferences.rows.density) {
        Text("Roomy").tag(RowLook.Density.roomy)
        Text(
          LocalizedStringResource("spacing.normal", defaultValue: "Normal", comment: "The usual room between posts")
        ).tag(RowLook.Density.normal)
        Text("Compact").tag(RowLook.Density.compact)
      }
      .accessibilityIdentifier("settings.density")
      Picker("Picture size", selection: $preferences.rows.pictures) {
        Text("Large").tag(RowLook.Pictures.large)
        Text("Medium").tag(RowLook.Pictures.medium)
        Text("Small").tag(RowLook.Pictures.small)
      }
      .accessibilityIdentifier("settings.pictureSize")
      Picker("Buttons under posts", selection: $preferences.rows.buttons) {
        Text(
          LocalizedStringResource(
            "buttons.shown", defaultValue: "Shown", comment: "The buttons under every post in a list")
        ).tag(RowLook.Buttons.shown)
        Text(
          LocalizedStringResource(
            "buttons.hidden", defaultValue: "Hidden", comment: "The buttons under every post in a list")
        ).tag(RowLook.Buttons.hidden)
      }
      .accessibilityIdentifier("settings.postButtons")
    } header: {
      Text("Posts")
    } note: {
      VStack(alignment: .leading, spacing: Space.small) {
        Text(
          """
          Without the buttons, a long press on a post has all that they do. What you did with a post then stands beside \
          its time. An opened post always has its buttons.
          """)
        if preferences.isZen { ZenNote() }
      }
    }
  }
}

/// The size of the text: iOS's until the switch is off, then the slider's, which begins there.
private struct TextSizeSection: View {
  @Binding var size: DynamicTypeSize?
  @Binding var held: DynamicTypeSize?
  @State private var isHeld = false
  /// iOS's while nothing is chosen.
  @Environment(\.dynamicTypeSize) private var current

  private static let sizes = DynamicTypeSize.allCases

  var body: some View {
    Section {
      Toggle(
        "Use the text size of iOS", isOn: Binding(get: { size == nil }, set: { size = $0 ? nil : current })
      )
      .accessibilityIdentifier("settings.followsTextSize")
      if let size {
        let step = Self.sizes.firstIndex(of: held ?? size) ?? 0
        Slider(
          value: Binding(get: { Double(step) }, set: { choose(Self.sizes[Int($0)]) }),
          in: 0...Double(Self.sizes.count - 1), step: 1
        ) {
          Text("Text size")
        } minimumValueLabel: {
          letter(13)
        } maximumValueLabel: {
          letter(24)
        } onEditingChanged: { isHeld in
          self.isHeld = isHeld
          if !isHeld, let held { (self.size, self.held) = (held, nil) }
        }
        .accessibilityValue(Text("Step \(step + 1) of \(Self.sizes.count)"))
        .accessibilityIdentifier("settings.textSize")
      }
    } header: {
      Text("Text size")
    } note: {
      Text("When this is off, every text of the app has the size chosen here.")
    }
  }

  /// VoiceOver changes the value without holding anything.
  private func choose(_ new: DynamicTypeSize) { if isHeld { held = new } else { size = new } }

  /// The two ends of the slider keep their size: they say which is which.
  private func letter(_ size: CGFloat) -> some View {
    Text(verbatim: "A").font(.system(size: size)).foregroundStyle(.textSecondary).accessibilityHidden(true)
  }
}
