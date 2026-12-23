import Compose
import NostrKit
import SwiftUI
import TimelineSources

/// A profile screen (decision 0002, "Profiles"): the list shown (`ProfileTimelineModel.shown`), its header first. The
/// models, the Profile tab's and the pushed ones, live and run with the tabs (`AccountTabsModel`), not with the
/// screen: SwiftUI ends a view's task when the view disappears (another tab, a screen pushed over it), and a run
/// started again builds the lists from the newest post.
struct ProfileView: View {
  let model: ProfileTimelineModel
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.accountWriter) private var writer
  @Environment(\.openConversation) private var openConversation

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
    .toolbar {
      if let writer, writer.account != model.author {
        ToolbarItem(placement: .topBarTrailing) { menu(writer) }
      }
    }
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }

  private func menu(_ writer: AccountWriter) -> some View {
    let isMuted = writer.mutes.isMuted(model.author)
    return Menu("More", systemImage: "ellipsis") {
      if writer.canWrite, let openConversation {
        Button("Message", systemImage: "envelope") {
          openConversation.handler(Conversation([model.author], without: writer.account))
        }
        .accessibilityIdentifier("profile.message")
      }
      Button(
        isMuted ? "Unmute this person" : "Mute this person", systemImage: isMuted ? "speaker.wave.2" : "speaker.slash"
      ) { writer.mutes.tapped(model.author, name: name) }
    }
    .accessibilityIdentifier("profile.menu")
  }

  /// The name the header shows. Read at the tap: the profile may arrive after the menu was made.
  private var name: String {
    let row = model.shown?.row(ProfileListState.headerRowID)
    guard case .profileHeader(let shown) = row?.content, let name = shown.header.profile?.name else {
      return HomeKeyLabel.short(model.author)
    }
    return NotSentSection.line(name)
  }
}
