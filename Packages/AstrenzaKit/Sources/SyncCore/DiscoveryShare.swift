import RelayCore

/// How much of a discovery is there, for the planet that turns meanwhile (docs/spec.md, "While something loads"). The
/// same relays are asked in every phase, so that all of them answered one says little: the phases are equal parts of
/// the whole, and the one that runs counts as far as its steps came and the requests of the last one were answered.
struct DiscoveryShare: Hashable, Sendable {
  private static let phases: [DiscoveryMachine.Phase] = [.account, .relayLists, .contactLists, .profiles, .nip05]

  private(set) var answers = RelayAnswers()
  private var relays: [RequestID: RelayURL] = [:]
  /// Of the step that runs.
  private var asked = 0
  private var heard = 0

  /// Another step, which waits for so many domains, or for requests that follow.
  mutating func begin(_ count: Int = 0) { (relays, asked, heard) = ([:], count, 0) }

  mutating func ask(_ relay: RelayURL, _ request: RequestID) {
    asked += 1
    relays[request] = relay
    answers.join(RelayAnswers(asked: [relay]))
  }

  /// `request`: nil for a domain.
  mutating func answered(_ request: RequestID? = nil) {
    heard += 1
    if let relay = request.flatMap({ relays[$0] }) { answers.join(RelayAnswers(answered: [relay])) }
  }

  /// `isOwnRelays`: there is the first phase alone, and nobody knows how often it asks: one part more is missing.
  mutating func reach(_ phase: DiscoveryMachine.Phase, step: Int, of steps: Int, isOwnRelays: Bool) {
    var part = Double(heard) / Double(max(asked, 1))
    if phase == .done {
      part = 1
    } else if isOwnRelays {
      part = Double(heard) / Double(asked + 1)
    } else if let phases = Self.phases.firstIndex(of: phase) {
      if [.relayLists, .contactLists, .profiles].contains(phase) { part = (Double(step) + part) / Double(steps) }
      part = (Double(phases) + part) / Double(Self.phases.count)
    }
    answers.join(RelayAnswers(reached: part))
  }
}
