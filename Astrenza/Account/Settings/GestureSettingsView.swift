import AstrenzaDesign
import SwiftUI
import ZapCore

/// "Gestures and feedback": what a swipe on a post does, and whether the phone answers with a tap of its own.
struct GestureSettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    Form {
      Section {
        picker("Short", .shortRight)
        picker("Long", .longRight)
      } header: {
        Text("Swipe right")
      } note: {
        Text("On a page that was opened from another one, a swipe to the right goes back.")
      }
      Section {
        picker("Short", .shortLeft)
        picker("Long", .longLeft)
      } header: {
        Text("Swipe left")
      } note: {
        Text("What a post cannot do, a swipe leaves out: not everybody can be zapped.")
      }
      Section {
        Button("Restore the default swipes") { preferences.swipes = SwipeChoices() }
          .disabled(preferences.swipes == SwipeChoices())
          .accessibilityIdentifier("settings.restoreSwipes")
      }
      Section {
        Picker("Haptics", selection: $preferences.haptics) {
          ForEach(Haptics.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .accessibilityIdentifier("settings.haptics")
        // So that one feels what was chosen.
        .onChange(of: preferences.haptics) { ButtonKind.main.feel() }
      } note: {
        switch preferences.haptics {
        case .none: Text("The iPhone stays still, whatever you tap.")
        case .gestures:
          Text(
            """
            A light tap from the iPhone when you react to a post, when a swipe or a pull is far enough, and when a \
            repost or a reaction from another account is done.
            """)
        case .buttons:
          Text(
            """
            Also a tap for the app’s buttons. The buttons iOS draws in the bars and the rows of the settings have \
            none.
            """)
        }
      }
      Section {
        Toggle("Sounds", isOn: $preferences.sounds)
          .accessibilityIdentifier("settings.sounds")
          // So that one hears what was switched on.
          .onChange(of: preferences.sounds) { ActionSound.sent.play() }
      } note: {
        Text(
          """
          Short sounds when you send something, react or repost, and when a pull is far enough. They are silent when \
          the iPhone is, and music goes on.
          """)
      }
    }
    .navigationTitle("Gestures and feedback")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func picker(_ title: LocalizedStringKey, _ place: SwipeChoices.Place) -> some View {
    Picker(title, selection: $preferences.swipes[place]) {
      // A long swipe passes the short one, so it always does something when that does.
      Text(place.isLong ? "Same as short" : "Nothing").tag(SwipeAction?.none)
      ForEach(SwipeAction.allCases.filter { $0 != .zap || ZapFeature.isOn }, id: \.self) { action in
        Label(action.title, systemImage: action.symbol).tag(SwipeAction?.some(action))
      }
    }
    .accessibilityIdentifier("settings.swipe.\(place.rawValue)")
  }
}

extension Haptics {
  fileprivate var title: LocalizedStringResource {
    switch self {
    case .none: LocalizedStringResource("haptics.none", defaultValue: "None", comment: "Haptics: nothing is felt")
    case .gestures: "Reactions and gestures"
    case .buttons: "All buttons"
    }
  }
}

extension SwipeAction {
  /// As the menus of a post name it.
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .reply: "Reply"
    case .repost: "Repost"
    case .quote: "Quote"
    case .react: "React"
    case .emoji: "Choose an emoji"
    case .zap: "Zap"
    case .share: "Share"
    case .conversation: "Open conversation"
    case .translate: "Translate"
    case .copyAddress: "Copy address"
    }
  }
}
