import Foundation
import Observation

/// What is chosen on "The far side of the moon" (docs/spec.md), and what this phone has seen of the app's surprises:
/// looks and plays for the whole app. Nothing here changes what is asked for, sent, kept or shown to anybody else.
@MainActor @Observable
final class FarSide {
  /// Nothing in a test hangs on what was chosen before.
  static let shared = FarSide(store: Chance.isOn ? UserDefaults.standard : seeds)

  /// What each value is stored under, beside `LaunchTaste.key`, `LaunchDiary.key` and `ChillTaste.key`.
  private enum Name {
    static let isKnown = "farSideKnown"
    static let looks = "farSideLooks"
    static let isPlain = "farSidePlain"
    static let seen = "surprisesSeen"
  }

  /// The page was found: "About Astrenza" has a row for it.
  var isKnown: Bool { didSet { store.set(isKnown ? true : nil, forKey: Name.isKnown) } }
  /// The start screen, and how often chance lets any surprise come (`often`).
  var start: LaunchTaste {
    didSet { store.set(start == LaunchTaste() ? nil : start.values, forKey: LaunchTaste.key) }
  }
  /// What was chosen for a place, by its name there or as `SurprisePlace.plain`; without one chance picks.
  var looks: [SurprisePlace: String] {
    didSet {
      let words = Dictionary(uniqueKeysWithValues: looks.map { ($0.key.rawValue, $0.value) })
      store.set(words.isEmpty ? nil : words, forKey: Name.looks)
    }
  }
  /// "Nothing but text": Home as the words of its posts (`PlainPost`).
  var isPlain: Bool { didSet { store.set(isPlain ? true : nil, forKey: Name.isPlain) } }
  /// What stands on the scenes of chill mode.
  var chill: ChillTaste {
    didSet { store.set(chill == ChillTaste() ? nil : chill.names, forKey: ChillTaste.key) }
  }
  /// Another day than today, for this start of the app only: it is written nowhere, so no day stays wrong.
  var day: FarSideDay?
  /// What was really seen, in its own place.
  private(set) var seen: Set<AppSurprise>
  @ObservationIgnored private let store: any PreferenceStore

  init(store: any PreferenceStore) {
    self.store = store
    isKnown = store.object(forKey: Name.isKnown) as? Bool ?? false
    start = LaunchTaste(values: store.object(forKey: LaunchTaste.key) as? [String: Any] ?? [:])
    let words = store.object(forKey: Name.looks) as? [String: String] ?? [:]
    looks = Dictionary(
      uniqueKeysWithValues: words.compactMap { place, look in SurprisePlace(rawValue: place).map { ($0, look) } })
    isPlain = store.object(forKey: Name.isPlain) as? Bool ?? false
    chill = ChillTaste(names: store.object(forKey: ChillTaste.key) as? [String] ?? [])
    seen = Set((store.object(forKey: Name.seen) as? [String] ?? []).compactMap(AppSurprise.init(rawValue:)))
  }

  var often: HowOften {
    get { start.jokes }
    set { start.jokes = newValue }
  }

  /// "Never" is for those as well that chance has no part in, such as the flag at the end of a list.
  var hasSurprises: Bool { often != .never }

  /// The choice for `place`, whose surprises are `kinds`. One that a later version named is no choice.
  func choice<Kind>(at place: SurprisePlace, among kinds: [Kind], name: (Kind) -> String) -> SurpriseChoice<Kind> {
    guard let look = looks[place] else { return .byChance }
    if look == SurprisePlace.plain { return .only(nil) }
    return kinds.first { name($0) == look }.map { .only($0) } ?? .byChance
  }

  /// What turns while something loads.
  var planet: SurpriseChoice<PlanetKind> {
    if let day { return .only(day.planet) }
    return choice(at: .loading, among: PlanetKind.all) { $0.name }
  }

  /// It was on the screen in its own place, and not on the page that lists it.
  func saw(_ surprise: AppSurprise) {
    guard !seen.contains(surprise) else { return }
    seen.insert(surprise)
    store.set(seen.map(\.rawValue).sorted(), forKey: Name.seen)
  }

  // MARK: - As it was

  var isAsItWas: Bool {
    start == LaunchTaste() && looks.isEmpty && day == nil && chill == ChillTaste() && !isPlain
  }

  /// Everything chosen here. What was seen and how long the starts took are no choices.
  func putBack() { (start, looks, day, chill, isPlain) = (LaunchTaste(), [:], nil, ChillTaste(), false) }

  // MARK: - The starts

  /// Read anew each time, as the start writes it too. Nobody but this page changes it while it is shown.
  var diary: LaunchDiary {
    access(keyPath: \.diary)
    return LaunchDiary(values: store.object(forKey: LaunchDiary.key) as? [String: Any] ?? [:])
  }

  func forgetStarts() {
    withMutation(keyPath: \.diary) {
      var diary = diary
      diary.forgetStarts()
      store.set(diary.values, forKey: LaunchDiary.key)
    }
  }

  private static var seeds: any PreferenceStore {
    #if DEBUG
      FixtureFarSide.store
    #else
      MemoryPreferences()
    #endif
  }
}

/// How often chance lets a small surprise come.
enum HowOften: String, CaseIterable, Sendable {
  case never
  case seldom
  case asMeant
  case often
  case always

  /// What becomes of `meant`, how often something is meant to come, 1 being always.
  func share(of meant: Double) -> Double {
    switch self {
    case .never: 0
    case .seldom: meant / 4
    case .asMeant: meant
    case .often: min(meant * 4, (1 + meant) / 2)
    case .always: 1
    }
  }

  /// The one of `kinds` that a throw between 0 and 1 picks. Nil is what they leave: the usual look.
  func pick<Kind>(from kinds: [Kind], by chance: Double, share: (Kind) -> Double) -> Kind? {
    let meant = kinds.reduce(0) { $0 + share($1) }
    guard meant > 0 else { return nil }
    let part = self.share(of: meant) / meant
    var left = chance
    return kinds.first { kind in
      defer { left -= share(kind) * part }
      return left < share(kind) * part
    }
  }
}

/// Who says which surprise comes.
enum SurpriseChoice<Kind> {
  case byChance
  /// Always this one, nil being the usual look.
  case only(Kind?)
}

extension SurpriseChoice: Sendable where Kind: Sendable {}

/// A place of the app whose look can be chosen.
enum SurprisePlace: String, CaseIterable {
  case loading
  case pull
  case heart
  case repost

  /// Chosen: the usual look, without a surprise.
  static let plain = "plain"
}
