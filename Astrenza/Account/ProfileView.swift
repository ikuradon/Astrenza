import Compose
import HomeTimeline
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
  /// Of the tab, for the profile that is its first screen.
  var taps: TabTaps?
  @Environment(\.alerts) private var alerts
  @State private var bellProblem: Alerts.BellProblem?

  var body: some View {
    Group {
      if let source = model.shown {
        // Each list is its own container: switching tabs builds the other with the header where it was.
        CollectionTimelineList(source: source, taps: taps)
          .id(ObjectIdentifier(source))
      } else {
        LatePlanet()
      }
    }
    .composesOverList(problem: model.problem ?? unsentPins, identifier: "profile")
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
        if let alerts, writer.account != author, alerts.hasBell(author, for: writer.account) {
          ToolbarItem(placement: .topBarTrailing) {
            Menu("Notifies you of new posts", systemImage: "bell.fill") {
              PostBellButton(alerts: alerts, person: author, account: writer.account, problem: $bellProblem)
            }
            .accessibilityIdentifier("profile.hasBell")
          }
        }
        if writer.account == author, let showSettings {
          ToolbarItem(placement: .topBarTrailing) {
            Button("Settings", systemImage: "gearshape") { showSettings.handler(nil) }
              .accessibilityIdentifier("profile.settings")
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu("More", systemImage: "ellipsis") {
            if writer.account != author { toPerson(author, writer) }
            Button("Search these posts", systemImage: "magnifyingglass") {
              model.openPage(.search(named: model.shownName(of: author)))
            }
            .accessibilityIdentifier("profile.search")
            MenuItems { [PersonMenu.addresses(of: author, writer: writer)] }
            if writer.account != author {
              MenuItems {
                [PersonMenu.mutes(of: author, as: .this { model.shownName(of: author) }, writer: writer)]
              }
            }
            if let event = showEvent(of: author, writer) { MenuItems { [[event]] } }
          }
          .accessibilityIdentifier("profile.menu")
        }
      }
    }
    .saysWhyNoBell($bellProblem, alerts: alerts, account: writer?.account, showSettings: showSettings)
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }

  /// The profile shows what was pinned here, and nobody else sees it yet.
  private var unsentPins: String? {
    guard let writer, writer.account == model.author, writer.hasUnsentPins else { return nil }
    return String(localized: "No relay took your pinned posts. Try again in Settings, under Not sent.")
  }

  /// What the menu offers about somebody else. Names are read at the tap: the profile may arrive after the menu was made.
  @ViewBuilder private func toPerson(_ author: PublicKey, _ writer: AccountWriter) -> some View {
    let isTimeline = timelines.shows(.home(of: author))
    if writer.canWrite {
      Button("Mention", systemImage: "at") {
        writer.compose(at: .newPost, mentioning: ComposedPerson(key: author, name: model.shownProfile?.publicName))
      }
      .accessibilityIdentifier("profile.mention")
    }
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
    if writer.canWrite {
      Button("Add to a list", systemImage: "text.badge.plus") {
        writer.lists.choosing = ListedPerson(id: author, name: model.shownName(of: author))
      }
      .accessibilityIdentifier("profile.addToList")
    }
    Button(writer.petnames.names[author] == nil ? "Give a name" : "Change the name you gave", systemImage: "pencil") {
      writer.naming = NamedPerson(id: author, profile: model.shownProfile)
    }
    .accessibilityIdentifier("profile.name")
    if let alerts {
      PostBellButton(alerts: alerts, person: author, account: writer.account, problem: $bellProblem)
    }
  }

  private func showEvent(of person: PublicKey, _ writer: AccountWriter) -> PostMenuItem? {
    PostMenuItem.showEvent { writer.showingEvent = .person(person) }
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
  /// What the header shows of them. From `rows`, which can be observed as `row(_:)` cannot: the header's row comes a
  /// frame after its list, and its profile later still.
  fileprivate var shownProfile: HomeProfile? {
    let row = shown?.rows.first { $0.id == ProfileListState.headerRowID }
    guard case .profileHeader(let shown) = row?.content else { return nil }
    return shown.header.profile
  }

  /// The name the header shows.
  fileprivate func shownName(of author: PublicKey) -> String {
    shownProfile?.name.map(NotSentSection.line) ?? HomeKeyLabel.short(author)
  }
}
