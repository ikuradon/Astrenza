import NostrKit
import Observation
import SwiftUI
import SyncCore
import TimelineSources

/// The `nostr:` links that other apps open (docs/spec.md, "Links from other apps"). One opens with the account that is
/// shown, on the tab that is shown. It waits for the tabs, and until nothing is being written any more, like a
/// notification of another account.
@MainActor @Observable
final class OutsideLinks {
  /// What the app asks or says of a link.
  enum Notice: Equatable {
    /// Anybody can write a link, so by itself it changes nothing here.
    case asksToAdd(TimelineSubject)
    case refuses(NostrLink)
  }

  var notice: Notice?
  @ObservationIgnored weak var app: AppModel?
  /// The one opened last. Already read: the text of a link is kept nowhere.
  @ObservationIgnored private(set) var waiting: NostrLink?

  func opened(_ link: NostrLink) {
    waiting = link
    openWaiting()
  }

  func openWaiting() {
    guard let link = waiting, let app, app.isOpen, app.tabs != nil, !app.sheets.areWrittenIn else { return }
    waiting = nil
    notice = nil
    OpenSheets.atOnce { app.closeSheets() }
    Task {
      // Behind a switch that is under way.
      await app.change { [self] in
        if let tabs = app.tabs { OpenSheets.atOnce { open(link, in: tabs) } }
      }
    }
  }

  private func open(_ link: NostrLink, in tabs: AccountTabsModel) {
    // A picture over the tabs makes way too.
    tabs.openedAlerts += 1
    let tab = tabs.selection
    switch link {
    case .person(let person): if tabs.top(of: tab) != .profile(person) { tabs.open(person, on: tab) }
    case .post(let post, let hints): tabs.open(post: post, hints: hints, on: tab)
    case .hashtag(let hashtag): tabs.open(hashtag: hashtag, on: tab)
    case .people(let pointer):
      if let timeline = tabs.timelines.timeline(ofList: pointer.coordinate) {
        tabs.showHome(timeline)
      } else {
        notice = .asksToAdd(.list(pointer.coordinate, hints: TimelineListChoice.hints(of: pointer)))
      }
    case .emoji(let pointer):
      tabs.session.writer.showingEmojiSet = EmojiSetAddress(
        set: pointer.coordinate, hints: TimelineListChoice.hints(of: pointer))
    case .privateKey, .unknown, .unreadable: notice = .refuses(link)
    }
  }

  /// The question was answered with yes.
  func add(_ subject: TimelineSubject) {
    guard let tabs = app?.tabs, case .list(let list, _) = subject else { return }
    tabs.timelines.add(.own(subject))
    // None when it could not be stored, which the tabs say.
    if let added = tabs.timelines.timeline(ofList: list) { tabs.showHome(added) }
  }
}

extension TimelinesModel {
  /// The one that shows this list, whatever relays it was added with.
  fileprivate func timeline(ofList list: EventCoordinate) -> UserTimeline? {
    listed.first { timeline in
      if case .list(let other, _) = timeline.subject { other == list } else { false }
    }
  }
}

extension View {
  /// What the app asks or says of a link that another app opened, over the tabs.
  func presentsNotices(of links: OutsideLinks) -> some View {
    alert(
      links.notice.map { Text($0.title) } ?? Text(verbatim: ""),
      isPresented: Binding(get: { links.notice != nil }, set: { if !$0 { links.notice = nil } }),
      presenting: links.notice
    ) { notice in
      if case .asksToAdd(let list) = notice {
        Button("Add") { links.add(list) }
        Button("Cancel", role: .cancel) {}
      } else {
        Button("OK", role: .cancel) {}
      }
    } message: {
      Text($0.message)
    }
  }
}

extension OutsideLinks.Notice {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .asksToAdd: "Add this list to your timelines?"
    case .refuses: "The link was not opened"
    }
  }

  fileprivate var message: LocalizedStringKey {
    switch self {
    case .asksToAdd:
      "The link leads to a list of people. Its timeline shows their posts, and stays on this device."
    case .refuses(.privateKey):
      "It holds a private key, which is kept nowhere. Never give yours to anyone."
    case .refuses(.unknown): "It leads to something Astrenza cannot show yet."
    case .refuses: "It is not a whole Nostr address. Part of it may be missing."
    }
  }
}
