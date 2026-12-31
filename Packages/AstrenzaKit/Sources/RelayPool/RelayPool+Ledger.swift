import NostrKit
import RelayCore

// What the pool tells and asks the app's connection ledger (decision 0002, "Connecting anew has a floor").
extension RelayPool {
  /// Something somebody waits for, for which nobody asks how often the app connected lately.
  enum Awaited: Hashable, Sendable {
    case messages(RequestID)
    case message(EventID)
  }

  /// The user pulled: the relays the app connected to too often lately are connected to all the same, each at most once
  /// a minute.
  public func passFloor() {
    for key in slots.keys.sorted() where isHeldByFloor(key) && ledger.pass(key.relay) { feed(.letThrough, to: key) }
  }

  private func isHeldByFloor(_ key: SessionKey) -> Bool {
    slots[key]?.session.connection.hold?.reason == .floor
  }

  /// Whether a socket may open; else the session hears until when none does.
  func mayConnect(_ key: SessionKey, incarnation: Int) -> Bool {
    let isAwaited = slots[key]?.awaited.isEmpty == false
    if let hold = ledger.begin(key.relay, rule: isAwaited ? .counted : environment.connectionRule, now: now) {
      feed(.heldBack(hold), to: key, incarnation: incarnation)
      return false
    }
    slots[key]?.isAttempting = true
    return true
  }

  /// The attempt of the session's present socket is over, if one ran. One the app ended itself reached nobody.
  func attemptEnded(_ key: SessionKey, reached: Bool) {
    guard slots[key]?.isAttempting == true else { return }
    slots[key]?.isAttempting = false
    ledger.ended(key.relay, reached: reached)
  }

  /// What the session hears of its connection's end. A relay that wants fewer connections is left alone; a signer or a
  /// wallet somebody waits for only backs off, as from any other failure.
  func closed(_ end: ConnectionEnd, by relay: RelayURL) -> SessionInput {
    guard end.isRefusal else { return .closed(end) }
    let until = ledger.refused(relay, retryAfter: end.retryAfter, now: now)
    guard environment.connectionRule == .held else { return .closed(end) }
    environment.meter?.count(.relay(relay)) { $0.failures += 1 }
    return .closed(end, refusedUntil: until)
  }

  /// Before it goes to the session, which would end a question at once while it is held back.
  func awaits(_ awaited: Awaited, on key: SessionKey) {
    slots[key]?.awaited.insert(awaited)
    if isHeldByFloor(key) { feed(.letThrough, to: key) }
  }

  func isOver(_ awaited: Awaited, on key: SessionKey) {
    slots[key]?.awaited.remove(awaited)
  }
}
