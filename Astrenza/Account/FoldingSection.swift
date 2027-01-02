import AstrenzaDesign
import HomeTimeline
import SwiftUI
import Sync

/// How strongly what looks like spam folds (docs/spec.md, "Search and hashtags"). It counts at once.
struct FoldingSection: View {
  let model: SettingsModel

  var body: some View {
    Section {
      Picker("Fold what looks like spam", selection: folding) {
        Text("Off").tag(SyncSettings.SpamFolding.off)
        Text("Standard").tag(SyncSettings.SpamFolding.standard)
        Text("Strong").tag(SyncSettings.SpamFolding.strong)
      }
      .accessibilityIdentifier("settings.spamFolding")
      if let error = model.foldingError { ProblemLine(error) }
    } note: {
      Text(
        """
        For posts by people you do not follow, in lists of hashtags, in searches, and in timelines of hashtags, \
        relays or a filter that names no people. Off folds nothing. Standard makes one line of a post with many \
        hashtags or a repeated text. Strong also folds one person's posts beyond \(SpamRules.mostPosts) within 24 \
        hours. Lists take a change over at their next refresh.
        """)
    }
  }

  private var folding: Binding<SyncSettings.SpamFolding> {
    Binding(get: { model.session.settings.spamFolding }, set: { chosen in Task { await model.fold(chosen) } })
  }
}
