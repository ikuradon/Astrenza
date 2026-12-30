import RelayCore

/// Which relays were asked for something that somebody waits for, and which of them have answered: what the planet's
/// orbit shows meanwhile (docs/spec.md, "While something loads"). One that did not answer yet, or never will, is asked.
public struct RelayAnswers: Hashable, Sendable {
  public private(set) var asked: Set<RelayURL>
  public private(set) var answered: Set<RelayURL>

  public init(asked: Set<RelayURL> = [], answered: Set<RelayURL> = []) {
    (self.asked, self.answered) = (asked.union(answered), answered)
  }

  /// More of the same wait: another question, or the same one a moment later.
  public mutating func join(_ more: RelayAnswers) {
    asked.formUnion(more.asked)
    answered.formUnion(more.answered)
  }
}
