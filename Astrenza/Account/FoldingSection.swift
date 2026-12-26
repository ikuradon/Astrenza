import HomeTimeline
import SwiftUI
import Sync

/// What leaves the lists or becomes one line: the mutes, and how strongly what looks like spam folds (docs/spec.md,
/// "Search and hashtags").
struct FoldingSection: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Section {
      NavigationLink("Mutes") { MutesView(writer: model.session.writer) }
        .accessibilityIdentifier("settings.mutes")
      Picker("Fold what looks like spam", selection: $model.draft.spamFolding) {
        Text("Off").tag(SyncSettings.SpamFolding.off)
        Text("Standard").tag(SyncSettings.SpamFolding.standard)
        Text("Strong").tag(SyncSettings.SpamFolding.strong)
      }
      .accessibilityIdentifier("settings.spamFolding")
    } footer: {
      Text(
        """
        For posts by people you do not follow, in lists of hashtags, in searches, and in timelines of hashtags, \
        relays or a filter that names no people. Off folds nothing. Standard makes one line of a post with many \
        hashtags or a repeated text. Strong also folds one person's posts beyond \(SpamRules.mostPosts) within 24 \
        hours. Lists take a change over at their next refresh.
        """)
    }
  }
}
