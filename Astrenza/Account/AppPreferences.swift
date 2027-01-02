import AstrenzaDesign
import Foundation
import HomeTimeline
import Observation
import SwiftUI
import UIKit

/// What is chosen for the whole app, whichever account is shown (docs/spec.md, "Settings"): each value is kept as soon
/// as it is set. What belongs to one account is in its store instead (`SyncSettings`).
@MainActor @Observable
final class AppPreferences {
  /// Those of the app that runs. Rows read them here: a cell of the timeline gets no SwiftUI environment.
  static var shared = AppPreferences(store: MemoryPreferences())

  /// What each value is stored under. Another name would lose what was chosen before.
  enum Name: String {
    case tabOrder
    case foldsBar
    case isZen
    case composeInBar
    case composeEdge
    case composeHeight
    case composeSlot
    case composeReplaces
    case composeFromEdge
    case absoluteTimes
    case tellsQuoted
    case remindsOfDescriptions
    case namesApp
    case appearance
    case textSize
    case accent
    case avatarForm
    case rowDensity
    case pictureSize
    case postButtons
    case masksPeople
    case opensWarnings
    case linkPlace
    case linksOpenTheirApps
    case postViewer
    case postAddress
    case articleViewer
    case articleAddress
    case swipes
    case haptics
    case sounds
    case developerMode
    /// Read and written by `Alerts`, which there is without a screen too.
    case alertWay
  }

  /// The tabs in the user's order (`TabOrder`).
  var tabs: [AccountTabsModel.Tab] {
    // Nothing is stored for the default, so a later version's default reaches who never changed it.
    didSet { keep(tabs == TabOrder.standard ? nil : tabs.map(\.rawValue), as: .tabOrder) }
  }
  /// The tab bar goes away while a list moves (`takesBarAway`).
  var foldsBar: Bool {
    didSet { keep(foldsBar, as: .foldsBar) }
  }
  /// "Zen mode": what stands beside the posts is gone, whatever was chosen for it (`Zen.swift`).
  var isZen: Bool {
    didSet { keep(isZen, as: .isZen) }
  }
  /// Where the button for a new post stands.
  var composePlace: ComposePlace {
    didSet {
      let usual = ComposePlace()
      func kept<Value: Equatable>(_ part: KeyPath<ComposePlace, Value>) -> Value? {
        composePlace[keyPath: part] == usual[keyPath: part] ? nil : composePlace[keyPath: part]
      }
      keep(kept(\.isInBar), as: .composeInBar)
      keep(kept(\.spot.edge)?.rawValue, as: .composeEdge)
      keep(kept(\.spot.height), as: .composeHeight)
      keep(kept(\.slot)?.rawValue, as: .composeSlot)
      keep(kept(\.replaced)?.rawValue, as: .composeReplaces)
    }
  }
  /// A finger that comes in over the right edge of a list opens the fan of that button (`TimelineSwipe`).
  var composesFromEdge: Bool {
    didSet { keep(composesFromEdge, as: .composeFromEdge) }
  }
  /// Posts say their date and time instead of their age (`PostTime`).
  var absoluteTimes: Bool {
    didSet { keep(absoluteTimes, as: .absoluteTimes) }
  }
  /// A new quote tells whose post it is (`ComposerModel.leftOut`).
  var tellsQuoted: Bool {
    didSet { keep(tellsQuoted, as: .tellsQuoted) }
  }
  /// The composer asks before pictures without a description are posted (`DescriptionReminder`).
  var remindsOfDescriptions: Bool {
    didSet { keep(remindsOfDescriptions, as: .remindsOfDescriptions) }
  }
  /// What the accounts post says that it was written with Astrenza (`FinishedPost.client`).
  var namesApp: Bool {
    didSet { keep(namesApp, as: .namesApp) }
  }
  var appearance: Appearance {
    didSet { keep(appearance.rawValue, as: .appearance) }
  }
  /// The size of every text of the app; nil: the one iOS has.
  var textSize: DynamicTypeSize? {
    didSet { keep(textSize.map { UIContentSizeCategory($0).rawValue }, as: .textSize) }
  }
  var accent: Accent {
    didSet { keep(accent.rawValue, as: .accent) }
  }
  /// The outline of every avatar (`AvatarShape`).
  var avatars: AvatarForm {
    didSet { keep(avatars.rawValue, as: .avatarForm) }
  }
  var rows: RowLook {
    didSet {
      keep(rows.density.rawValue, as: .rowDensity)
      keep(rows.pictures.rawValue, as: .pictureSize)
      keep(rows.buttons.rawValue, as: .postButtons)
    }
  }
  /// Everybody but the phone's own accounts is a planet with its name (`PeopleMask`): `PetnamesModel` gives it to whatever
  /// shows people.
  var masksPeople: Bool {
    didSet { keep(masksPeople, as: .masksPeople) }
  }
  /// What a content warning covers is open in the posts a list takes from now on.
  var opensWarnings: Bool {
    didSet { keep(opensWarnings, as: .opensWarnings) }
  }
  /// Where `WebLinks` opens a page.
  var linkPlace: LinkPlace {
    didSet { keep(linkPlace.rawValue, as: .linkPlace) }
  }
  /// A link is offered to the app it belongs to first.
  var linksOpenTheirApps: Bool {
    didSet { keep(linksOpenTheirApps, as: .linksOpenTheirApps) }
  }
  /// The site a post opens on with "Open in browser" (`WebLinks.page`).
  var postPages: WebPages {
    didSet { keep(postPages, as: .postViewer, .postAddress) }
  }
  /// The same for an article, "Read the article" too.
  var articlePages: WebPages {
    didSet { keep(articlePages, as: .articleViewer, .articleAddress) }
  }
  /// What the four swipes on a post do.
  var swipes: SwipeChoices {
    didSet { keep(swipes.stored, as: .swipes) }
  }
  /// What the finger feels: gestures (`tapFeedback`, `PullFeedback`, the swipes), and the buttons too if wanted.
  var haptics: Haptics {
    didSet { keep(haptics.rawValue, as: .haptics) }
  }
  /// What was done here sounds (`ActionSound`).
  var sounds: Bool {
    didSet { keep(sounds, as: .sounds) }
  }
  /// The menus have "Show event".
  var developerMode: Bool {
    didSet { keep(developerMode, as: .developerMode) }
  }
  @ObservationIgnored private let store: any PreferenceStore

  init(store: any PreferenceStore) {
    self.store = store
    func stored<Value>(_ name: Name, as type: Value.Type = Value.self) -> Value? {
      store.object(forKey: name.rawValue) as? Value
    }
    /// A word a later version wrote and this one does not know is no choice.
    func choice<Choice: RawRepresentable<String>>(_ name: Name) -> Choice? {
      guard let word: String = stored(name) else { return nil }
      return Choice(rawValue: word)
    }
    func pages(_ viewer: Name, _ address: Name) -> WebPages {
      WebPages(viewer: choice(viewer) ?? .njump, address: stored(address) ?? "")
    }
    tabs = TabOrder.complete(stored(.tabOrder) ?? [])
    foldsBar = stored(.foldsBar) ?? false
    isZen = stored(.isZen) ?? false
    composePlace = ComposePlace(
      isInBar: stored(.composeInBar) ?? false,
      spot: ComposeSpot(edge: choice(.composeEdge) ?? .right, height: stored(.composeHeight) ?? 1),
      slot: choice(.composeSlot) ?? .middle,
      replaced: choice(.composeReplaces).flatMap { ComposePlace.replaceable.contains($0) ? $0 : nil } ?? .profile)
    composesFromEdge = stored(.composeFromEdge) ?? false
    absoluteTimes = stored(.absoluteTimes) ?? false
    tellsQuoted = stored(.tellsQuoted) ?? true
    remindsOfDescriptions = stored(.remindsOfDescriptions) ?? false
    namesApp = stored(.namesApp) ?? false
    appearance = choice(.appearance) ?? .system
    textSize = stored(.textSize, as: String.self).flatMap {
      DynamicTypeSize(UIContentSizeCategory(rawValue: $0))
    }
    accent = choice(.accent) ?? .violet
    avatars = choice(.avatarForm) ?? .round
    rows = RowLook(
      density: choice(.rowDensity) ?? .normal, pictures: choice(.pictureSize) ?? .large,
      buttons: choice(.postButtons) ?? .shown)
    masksPeople = stored(.masksPeople) ?? false
    opensWarnings = stored(.opensWarnings) ?? false
    linkPlace = choice(.linkPlace) ?? .app
    linksOpenTheirApps = stored(.linksOpenTheirApps) ?? false
    postPages = pages(.postViewer, .postAddress)
    articlePages = pages(.articleViewer, .articleAddress)
    swipes = SwipeChoices(stored: stored(.swipes) ?? [:])
    haptics = Haptics(stored: store.object(forKey: Name.haptics.rawValue)) ?? .gestures
    sounds = stored(.sounds) ?? false
    developerMode = stored(.developerMode) ?? false
  }

  private func keep(_ value: Any?, as name: Name) { store.set(value, forKey: name.rawValue) }

  /// Nothing for njump.me and for an empty address: a later version's default reaches who chose nothing.
  private func keep(_ pages: WebPages, as viewer: Name, _ address: Name) {
    keep(pages.viewer == .njump ? nil : pages.viewer.rawValue, as: viewer)
    keep(pages.address.isEmpty ? nil : pages.address, as: address)
  }
}

/// Light or dark, for the whole app.
enum Appearance: String, CaseIterable {
  case system, light, dark

  var style: UIUserInterfaceStyle {
    switch self {
    case .system: .unspecified
    case .light: .light
    case .dark: .dark
    }
  }
}

/// Where `AppPreferences` are kept: the user defaults, or memory for the fixture account and the tests.
@MainActor
protocol PreferenceStore: AnyObject {
  func object(forKey name: String) -> Any?
  /// Nil: as if nothing was ever chosen.
  func set(_ value: Any?, forKey name: String)
}

extension UserDefaults: PreferenceStore {}

final class MemoryPreferences: PreferenceStore {
  private var values: [String: Any]

  init(_ values: [String: Any] = [:]) { self.values = values }

  func object(forKey name: String) -> Any? { values[name] }
  func set(_ value: Any?, forKey name: String) { values[name] = value }
}
