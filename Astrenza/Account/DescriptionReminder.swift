import Pictures
import SwiftUI

/// Asks before pictures without a description are posted, for those who want that (docs/spec.md, "Pictures in a post").
struct DescriptionReminder: ViewModifier {
  static let key = "remindsOfDescriptions"

  let model: ComposerModel
  @Binding var isShown: Bool
  @Binding var described: DraftPicture?
  let post: () -> Void

  func body(content: Content) -> some View {
    let missing = model.pictures.undescribed
    content.alert("\(missing.count) pictures have no description", isPresented: $isShown) {
      Button("Describe") {
        guard let first = missing.first else { return }
        // The picture of another post of the thread comes with its post.
        if let number = model.thread.posts.firstIndex(where: { $0.id == first.post }) { model.show(number) }
        described = first
      }
      Button("Post anyway", action: post)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("People who cannot see them are told nothing about them.")
    }
  }
}

/// Switches it on.
struct DescriptionReminderToggle: View {
  @AppStorage(DescriptionReminder.key) private var reminds = false

  var body: some View {
    Toggle("Remind me to describe pictures", isOn: $reminds)
      .accessibilityIdentifier("settings.remindsOfDescriptions")
  }
}
