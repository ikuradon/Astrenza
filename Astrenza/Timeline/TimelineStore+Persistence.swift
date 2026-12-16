import Foundation
import TimelineSources

/// Reading-position persistence, and the stable hash that seeds per-row resolve schedules.
extension TimelineStore {
  // MARK: Persistence

  private var anchorDefaultsKey: String { "timeline.readingAnchor.\(persistenceScope).\(seed)" }

  func persistReadingAnchor(to defaults: UserDefaults = .standard) {
    guard let readingAnchor, let data = try? JSONEncoder().encode(readingAnchor) else { return }
    defaults.set(data, forKey: anchorDefaultsKey)
  }

  func loadPersistedAnchor(from defaults: UserDefaults = .standard) -> TimelineAnchor? {
    guard let data = defaults.data(forKey: anchorDefaultsKey) else { return nil }
    return try? JSONDecoder().decode(TimelineAnchor.self, from: data)
  }

  /// FNV-1a, stable across launches (unlike `Hasher`).
  static func stableHash(_ string: String) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in string.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01B3
    }
    return hash
  }
}
