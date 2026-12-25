import Foundation
import Observation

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
  @ObservationIgnored private let store: any PreferenceStore

  init(store: any PreferenceStore) {
    self.store = store
    tabs = TabOrder.complete(store.object(forKey: Name.tabOrder.rawValue) as? [String] ?? [])
    absoluteTimes = store.object(forKey: Name.absoluteTimes.rawValue) as? Bool ?? false
    remindsOfDescriptions = store.object(forKey: Name.remindsOfDescriptions.rawValue) as? Bool ?? false
  }

  private func keep(_ value: Any?, as name: Name) { store.set(value, forKey: name.rawValue) }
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
  private var values: [String: Any] = [:]

  func object(forKey name: String) -> Any? { values[name] }
  func set(_ value: Any?, forKey name: String) { values[name] = value }
}
