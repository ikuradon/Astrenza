import RelayCore

/// Which relays were asked for something that somebody waits for, and which of them answered all of it: what the
/// planet's orbit shows meanwhile (docs/spec.md, "While something loads"). One that did not answer yet, or never will,
/// is asked.
public struct RelayAnswers: Hashable, Sendable {
  public private(set) var asked: Set<RelayURL>
  public private(set) var answered: Set<RelayURL>
  /// The relays that sent some of it and not all, each with the second from which down it may have more. Who asks for
  /// posts that must not be taken for whole needs it: how a question ends does not say how far a relay came that went
  /// silent in the middle.
  public private(set) var begun: [RelayURL: Int64]
  /// How much of everything is there, up to 1, where the answers of these relays are not all of it, because more is
  /// asked after them.
  public private(set) var reached: Double?

  public init(
    asked: Set<RelayURL> = [], answered: Set<RelayURL> = [], begun: [RelayURL: Int64] = [:], reached: Double? = nil
  ) {
    self.asked = asked.union(answered).union(begun.keys)
    (self.answered, self.begun, self.reached) = (answered, begun, reached)
  }

  /// How much is there, up to 1; nil: nobody answered yet, so nobody knows.
  public var part: Double? {
    answered.isEmpty ? nil : reached ?? Double(answered.count) / Double(asked.count)
  }

  /// The answers to one of several questions, of which nobody knows how many follow: they are one part more than there
  /// are relays, which is missing until the wait is over.
  public var goingOn: RelayAnswers {
    RelayAnswers(asked: asked, answered: answered, reached: Double(answered.count) / Double(asked.count + 1))
  }

  /// More of the same wait: another question, or the same one a moment later. What was reached stays.
  public mutating func join(_ more: RelayAnswers) {
    asked.formUnion(more.asked)
    answered.formUnion(more.answered)
    begun = begun.merging(more.begun) { $1 }.filter { !answered.contains($0.key) }
    reached = [reached, more.reached].compactMap(\.self).max()
  }
}
