import NostrKit
import SwiftUI

/// A profile opened from a row, pushed on the tab's navigation stack: the author's key, and the push's number (the
/// same author pushed twice is two screens, each with its model).
struct ProfileRoute: Hashable {
  let author: PublicKey
  let number: Int
}

/// A profile screen (decision 0002, "Profiles"): the list shown (`ProfileTimelineModel.shown`), its header first. The
/// models, the Profile tab's and the pushed ones, live and run with the tabs (`AccountTabsModel`), not with the
/// screen: SwiftUI ends a view's task when the view disappears (another tab, a screen pushed over it), and a run
/// started again builds the lists from the newest post.
struct ProfileView: View {
  let model: ProfileTimelineModel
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
  }
}
