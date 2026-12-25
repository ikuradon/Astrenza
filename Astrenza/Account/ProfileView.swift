import Compose
import NostrKit
import SwiftUI
import SyncCore
import TimelineSources
import ZapCore

/// A profile screen (decision 0002, "Profiles"): the list shown (`ProfileTimelineModel.shown`), its header first. The
/// models, the Profile tab's and the pushed ones, live and run with the tabs (`AccountTabsModel`), not with the
/// screen: SwiftUI ends a view's task when the view disappears (another tab, a screen pushed over it), and a run
/// started again builds the lists from the newest post.
struct ProfileView: View {
  let model: ProfileTimelineModel
  let timelines: TimelinesModel
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.accountWriter) private var writer
  @Environment(\.openConversation) private var openConversation
  @Environment(\.showSettings) private var showSettings

  var body: some View {
    Group {
      if let source = model.shown {
        // Each list is its own container: switching tabs builds the other with the header where it was.
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
      } else {
        LatePlanet()
      }
    }
    .composesOverList(problem: model.problem, identifier: "profile")
    // A tap on the author shown here opens nothing more.
    .environment(
      \.timelineOpenAuthor,
      TimelineOpenAuthor { [author = model.author, openAuthor] in
        if $0 != author { openAuthor.handler($0) }
      }
    )
    .modifier(ProfileTitle(model: model))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(removing: .title)
    .toolbar {
      if let writer, let author = model.author {
        if ZapFeature.isOn, writer.account != author {
          ToolbarItem(placement: .topBarTrailing) {
            Button("Zap", systemImage: "bolt") { writer.zap(author) }
              .accessibilityIdentifier("profile.zap")
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          if writer.account != author {
            menu(of: author, writer)
          } else if let showSettings {
            Button("Settings", systemImage: "gearshape", action: showSettings.handler)
              .accessibilityIdentifier("profile.settings")
          }
        }
      }
    }
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }

  private func menu(of author: PublicKey, _ writer: AccountWriter) -> some View {
    let isMuted = writer.mutes.isMuted(author)
    let isTimeline = timelines.shows(.home(of: author))
    return Menu("More", systemImage: "ellipsis") {
      if writer.canWrite, let openConversation {
        Button("Message", systemImage: "envelope") {
          openConversation.handler(Conversation([author], without: writer.account))
        }
        .accessibilityIdentifier("profile.message")
      }
      Button(
        isTimeline ? "Their Home is in timelines" : "Add their Home to timelines",
        systemImage: "rectangle.stack.badge.plus"
      ) { timelines.addAndAnnounce(.home(of: author)) }
      .disabled(isTimeline)
      .accessibilityIdentifier("profile.addTimeline")
      // The name is read at the tap: the profile may arrive after the menu was made.
      Button(
        isMuted ? "Unmute this person" : "Mute this person", systemImage: isMuted ? "speaker.wave.2" : "speaker.slash"
      ) { writer.mutes.tapped(author, name: model.shownName(of: author)) }
    }
    .accessibilityIdentifier("profile.menu")
  }
}

/// The planet, once it is worth it: most profiles show before.
private struct LatePlanet: View {
  @State private var isLate = false

  var body: some View {
    ZStack {
      Color.clear
      if isLate { LoadingPlanet() }
    }
    .task {
      try? await Task.sleep(for: ProfileTimelineModel.Times.planet)
      isLate = !Task.isCancelled
    }
  }
}

/// The person's name, for VoiceOver and the way back to the screen: in the bar the avatar stands for them (`ProfileTop`).
/// Apart from the screen, so that a change of the rows makes the title again and nothing else.
private struct ProfileTitle: ViewModifier {
  let model: ProfileTimelineModel

  func body(content: Content) -> some View {
    content.navigationTitle(model.author.map { Text(verbatim: model.shownName(of: $0)) } ?? Text("Profile"))
  }
}

extension ProfileTimelineModel {
  /// The name the header shows. From `rows`, which can be observed as `row(_:)` cannot: the header's row comes a frame
  /// after its list, and its profile later still.
  fileprivate func shownName(of author: PublicKey) -> String {
    let row = shown?.rows.first { $0.id == ProfileListState.headerRowID }
    guard case .profileHeader(let shown) = row?.content, let name = shown.header.profile?.name else {
      return HomeKeyLabel.short(author)
    }
    return NotSentSection.line(name)
  }
}
