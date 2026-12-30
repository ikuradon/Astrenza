import Observation
import SyncCore

/// The relays that a pull or an empty list waits for, for the planet that stands for the wait (docs/spec.md, "While
/// something loads"). Whoever asks them says what it hears, and when nobody is waited for any more.
@MainActor @Observable
public final class RelayWait {
  /// Nil until one answered: what is not known is not said.
  public private(set) var answers: RelayAnswers?

  public init() {}

  /// Joins what one of the questions heard so far.
  public func hear(_ more: RelayAnswers) {
    var all = answers ?? RelayAnswers()
    all.join(more)
    if !all.answered.isEmpty, all != answers { answers = all }
  }

  public func end() {
    if answers != nil { answers = nil }
  }
}
