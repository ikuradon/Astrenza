import NostrKit
import SwiftUI

/// A profile opened from a row: the author's key, pushed on the tab's navigation stack.
struct ProfileRoute: Hashable {
  let author: PublicKey
}

/// A profile screen (decision 0002, "Profiles"): the list shown (`ProfileTimelineModel.shown`), its header first. A
/// pushed profile runs its own model; the Profile tab's runs with the tabs (`AccountTabsModel`).
struct ProfileView: View {
  let model: ProfileTimelineModel
  /// The screen runs the model itself (a pushed profile).
  var runs = false
  @Environment(\.timelineOpenAuthor) private var openAuthor

  var body: some View {
    Group {
      if let source = model.shown {
        // Each list is its own container: switching tabs builds the other with the header where it was.
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
      } else {
        ProgressView()
      }
    }
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle")
          .font(.callout)
          .lineLimit(2)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.thickMaterial, in: .rect(cornerRadius: 12))
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
          .accessibilityIdentifier("profile.problem")
      }
    }
    // A tap on the author shown here opens nothing more.
    .environment(
      \.timelineOpenAuthor,
      TimelineOpenAuthor { [author = model.author, openAuthor] in
        if $0 != author { openAuthor.handler($0) }
      }
    )
    .navigationTitle("Profile")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
    .task {
      guard runs else { return }
      await model.run()
    }
  }
}

/// A pushed profile: its model lives as long as the screen.
struct PushedProfileView: View {
  @State private var model: ProfileTimelineModel

  init(session: AccountSession, author: PublicKey) {
    _model = State(initialValue: ProfileTimelineModel(session: session, author: author))
  }

  var body: some View {
    ProfileView(model: model, runs: true)
  }
}
