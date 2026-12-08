import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store

/// The relay limits the pool learned from refusals, kept in the store's `learned_limit` table between launches
/// (decision 0002, "Transport": learned limits persist per relay; M2b-3: their times are wall-clock times, stored to the
/// second). A read or write failure only loses what was learned, which the pool learns again from the next refusal.
public struct StoredLearnedLimits: LearnedLimitsPersistence {
  let store: GRDBStore

  public init(store: GRDBStore) {
    self.store = store
  }

  public func load(relay: RelayURL) async -> PersistedLearnedLimits? {
    // The store reads times back through a clock; here the "clock" is wall time in milliseconds.
    guard let learned = try? store.learnedLimits(relay: relay, monotonic: { Instant(milliseconds: $0 * 1000) }) else {
      return nil
    }
    return PersistedLearnedLimits(
      concurrencyCap: learned.concurrencyCap, rateLevel: learned.rateLevel, refusedShapes: learned.refusedShapes,
      classes: learned.classes, learnedAtUnixMilliseconds: learned.learnedAt.mapValues(\.milliseconds))
  }

  public func save(_ limits: PersistedLearnedLimits, relay: RelayURL) async {
    var learned = LearnedLimits()
    learned.concurrencyCap = limits.concurrencyCap
    learned.rateLevel = limits.rateLevel
    learned.refusedShapes = limits.refusedShapes
    learned.classes = limits.classes
    learned.learnedAt = limits.learnedAtUnixMilliseconds.mapValues { Instant(milliseconds: $0) }
    try? store.saveLearnedLimits(learned, relay: relay) { $0.milliseconds / 1000 }
  }
}
