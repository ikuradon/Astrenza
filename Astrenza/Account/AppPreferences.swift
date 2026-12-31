import Foundation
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
    case absoluteTimes
    case remindsOfDescriptions
    case appearance
    case textSize
    case rowDensity
    case pictureSize
    case opensWarnings
    case linkPlace
    case linksOpenTheirApps
    case swipes
    case haptics
    case developerMode
    /// Read and written by `Alerts`, which there is without a screen too.
    case alertWay
  }

  /// The tabs in the user's order (`TabOrder`).
  var tabs: [AccountTabsModel.Tab] {
    // Nothing is stored for the default, so a later version's default reaches who never changed it.
    didSet { keep(tabs == TabOrder.standard ? nil : tabs.map(\.rawValue), as: .tabOrder) }
  }
  /// Posts say their date and time instead of their age (`PostTime`).
  var absoluteTimes: Bool {
    didSet { keep(absoluteTimes, as: .absoluteTimes) }
  }
  /// The composer asks before pictures without a description are posted (`DescriptionReminder`).
  var remindsOfDescriptions: Bool {
    didSet { keep(remindsOfDescriptions, as: .remindsOfDescriptions) }
  }
  var appearance: Appearance {
    didSet { keep(appearance.rawValue, as: .appearance) }
  }
  /// The size of every text of the app; nil: the one iOS has.
  var textSize: DynamicTypeSize? {
    didSet { keep(textSize.map { UIContentSizeCategory($0).rawValue }, as: .textSize) }
  }
  var rows: RowLook {
    didSet {
      keep(rows.density.rawValue, as: .rowDensity)
      keep(rows.pictures.rawValue, as: .pictureSize)
    }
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
  /// What the four swipes on a post do.
  var swipes: SwipeChoices {
    didSet { keep(swipes.stored, as: .swipes) }
  }
  /// The phone answers a tap on a heart, and a swipe and a pull under the finger (`tapFeedback`, `PullFeedback`).
  var haptics: Bool {
    didSet { keep(haptics, as: .haptics) }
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
    tabs = TabOrder.complete(stored(.tabOrder) ?? [])
    absoluteTimes = stored(.absoluteTimes) ?? false
    remindsOfDescriptions = stored(.remindsOfDescriptions) ?? false
    appearance = choice(.appearance) ?? .system
    textSize = stored(.textSize, as: String.self).flatMap {
      DynamicTypeSize(UIContentSizeCategory(rawValue: $0))
    }
    rows = RowLook(density: choice(.rowDensity) ?? .normal, pictures: choice(.pictureSize) ?? .large)
    opensWarnings = stored(.opensWarnings) ?? false
    linkPlace = choice(.linkPlace) ?? .app
    linksOpenTheirApps = stored(.linksOpenTheirApps) ?? false
    swipes = SwipeChoices(stored: stored(.swipes) ?? [:])
    haptics = stored(.haptics) ?? true
    developerMode = stored(.developerMode) ?? false
  }

  private func keep(_ value: Any?, as name: Name) { store.set(value, forKey: name.rawValue) }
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
