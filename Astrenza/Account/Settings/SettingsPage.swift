import NostrKit
import SwiftUI

/// A page of the settings (docs/spec.md, "Settings"), as the stack of their sheet holds it.
enum SettingsPage: Hashable {
  case unsent
  /// Of any account on this device. The pages below it are there for the one shown.
  case account(PublicKey)
  case signing
  case ownRelays
  case messageRelays
  case reading
  case mutes
  case timelines
  case emoji
  case ownEmoji
  case emojiSet(EmojiSetAddress)
  case mediaServer
  case pictureServer
  case zaps
  // For the whole app.
  case display
  case links
  case gestures
  case tabs
  case composeButton
  case alerts
  /// What one account is told of.
  case accountAlerts(PublicKey)
  /// The push servers of one account, and one of them.
  case pushServers(PublicKey)
  case pushServer(PushServers.Place)
  case appIcon
  case writing
  case storage
  case dataUse
  case advanced
  case diagnostics
  case unrouted(UnroutedPeople)
  case about
  case licences
  // Behind the planet of `about`: how the app starts and what it plays (docs/spec.md, "The far side of the moon").
  case farSide
  case farSideLook(SurprisePlace)
  case farSideFound
  case farSideStarts

  /// Of the row that leads to it.
  var identifier: String {
    switch self {
    case .account: "settings.account"
    case .accountAlerts: "settings.accountAlerts"
    case .pushServers: "settings.pushServers"
    case .pushServer: "settings.pushServer"
    case .emojiSet: "settings.emojiSet"
    case .farSideLook(let place): "settings.farSide.\(place)"
    default: "settings.\(self)"
    }
  }

  /// The pages on the way to it, itself last: Back leads through them.
  func path(on account: PublicKey) -> [SettingsPage] {
    switch self {
    case .signing, .ownRelays, .messageRelays, .reading, .mutes, .timelines, .emoji, .mediaServer, .pictureServer,
      .zaps:
      [.account(account), self]
    case .ownEmoji, .emojiSet: [.account(account), .emoji, self]
    case .diagnostics: [.advanced, self]
    case .unrouted: [.advanced, .diagnostics, self]
    case .licences, .farSide: [.about, self]
    case .farSideLook, .farSideFound, .farSideStarts: [.about, .farSide, self]
    case .accountAlerts, .pushServers: [.alerts, self]
    case .pushServer(let place): [.alerts, .pushServers(place.account), self]
    case .unsent, .account, .display, .links, .gestures, .tabs, .composeButton, .alerts, .appIcon, .writing,
      .storage, .dataUse, .advanced, .about:
      [self]
    }
  }
}

extension AccountTabsModel {
  /// Opens the settings, at one of their pages when something there is meant.
  func showSettings(_ page: SettingsPage? = nil) {
    settingsPath = page?.path(on: session.account) ?? []
    isShowingSettings = true
  }
}

/// The page itself.
struct SettingsPageView: View {
  let page: SettingsPage
  let app: AppModel
  let tabs: AccountTabsModel

  private var model: SettingsModel { tabs.settings }
  private var writer: AccountWriter { model.session.writer }

  var body: some View {
    content.writerBanner(hasWriterBanner ? nil : writer)
  }

  @ViewBuilder private var content: some View {
    switch page {
    case .unsent: NotSentView(writer: writer, owner: app.accounts.count > 1 ? app.title(of: writer.account) : nil)
    case .account(let account): AccountSettingsView(account: account, app: app, tabs: tabs)
    case .signing: SigningSettingsView(model: model.privateKey)
    case .ownRelays: OwnRelaysView(model: model.ownRelays, keepsChanges: true)
    case .messageRelays: OwnRelaysView(model: model.messageRelays, keepsChanges: true)
    case .reading: ReadingSettingsView(model: model)
    case .mutes: MutesView(writer: writer, folding: model)
    case .timelines: TimelinesPage(timelines: tabs.timelines, people: tabs.messages.people)
    case .emoji:
      EmojiListView(writer: writer, people: tabs.messages.people) { set in
        tabs.settingsPath.append(.emojiSet(set))
      }
    case .ownEmoji: OwnEmojiView(writer: writer)
    case .emojiSet(let set): EmojiSetView(address: allowed(set), writer: writer, people: tabs.messages.people)
    case .mediaServer: MediaServerView(model: model.session.mediaServer)
    case .pictureServer: PictureServerView(model: model.pictureServer, keepsChanges: true)
    case .zaps: ZapSettingsView(writer: writer)
    case .display: DisplaySettingsView(preferences: app.preferences)
    case .links: LinksSettingsView(preferences: app.preferences)
    case .gestures: GestureSettingsView(preferences: app.preferences)
    case .tabs: TabOrderView(preferences: app.preferences)
    case .composeButton: ComposeButtonSettingsView(preferences: app.preferences)
    case .alerts: AlertSettingsView(app: app)
    case .accountAlerts(let account): AccountAlertsView(account: account, app: app)
    case .pushServers(let account): PushServersView(account: account, app: app)
    case .pushServer(let place): PushServerView(place: place, app: app)
    case .appIcon: AppIconView()
    case .writing: WritingSettingsView(preferences: app.preferences)
    case .storage: StorageView(app: app, model: app.storage)
    case .dataUse: DataUseView(model: app.dataUse)
    case .advanced: AdvancedSettingsView(preferences: app.preferences)
    case .diagnostics:
      DiagnosticsView(session: model.session, timeline: tabs.home) { tabs.settingsPath.append(.unrouted($0)) }
    case .unrouted(let group): UnroutedPeopleView(group: group, people: tabs.messages.people, open: openProfile)
    case .about:
      // Once, however quickly the planet was tapped.
      AboutView { if tabs.settingsPath.last != .farSide { tabs.settingsPath.append(.farSide) } }
    case .licences: LicencesView()
    case .farSide:
      FarSideView(
        farSide: .shared, account: model.session.account, rows: { tabs.home.source?.rows ?? [] },
        leave: { tabs.settingsPath.removeAll { $0 == .farSide } })
    case .farSideLook(let place): SurpriseChoiceView(place: place, farSide: .shared)
    case .farSideFound: FoundView(farSide: .shared, account: model.session.account.hex)
    case .farSideStarts: StartTimesView(farSide: .shared)
    }
  }

  /// The relays an address names are asked only when "Ask relays named in posts" is on.
  private func allowed(_ set: EmojiSetAddress) -> EmojiSetAddress {
    model.session.settings.asksNamedRelays ? set : EmojiSetAddress(set: set.set)
  }

  /// On the tab under the settings, which close for it.
  private func openProfile(_ person: PublicKey) {
    tabs.isShowingSettings = false
    tabs.open(person, on: tabs.selection)
  }

  /// These stand elsewhere too and bring their own.
  private var hasWriterBanner: Bool {
    switch page {
    case .ownRelays, .messageRelays, .mediaServer: true
    default: false
    }
  }
}

extension AppModel {
  /// What the lists of accounts call it.
  func title(of account: PublicKey) -> String { accounts.first { $0.account == account }?.title ?? "" }
}
