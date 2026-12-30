import AstrenzaCore

/// How often the app connected to each relay lately, and which of them want fewer connections (decision 0002,
/// "Connecting anew has a floor"). One for the whole app: a relay counts what comes from an address, whichever account
/// or signer it is for.
///
/// A relay has five connections saved up and gets one more a minute. Only what reached it uses one: on a train most
/// attempts reach nobody, and if they counted, a short tunnel would bar every relay for the rest of the minute.
public struct ConnectionLedger: Hashable, Sendable {
  /// Whether a wish is held back at all. What somebody waits for is only counted: a signature, a payment, a message.
  public enum Rule: Hashable, Sendable {
    case held
    case counted
  }

  public static let saved: Int64 = 5
  public static let oneMoreEvery = Interval.minutes(1)
  public static let passEvery = Interval.minutes(1)
  public static let firstRefusalWait = Interval.seconds(30)
  public static let longestRefusalWait = Interval.minutes(15)

  private struct Line: Hashable, Sendable {
    /// When all five are saved up again.
    var fullAt = Instant.zero
    /// Attempts that run: each may turn out to have reached the relay.
    var running: Int64 = 0
    var passedAt: Instant?
    var hasPass = false
    /// Refusals since the last connection that proved healthy.
    var refusals = 0
    var refusedUntil: Instant?
  }

  private var lines: [RelayURL: Line] = [:]

  public init() {}

  /// Somebody wants to connect. Nil: go ahead, and say how it went (`ended`). Else until when nobody does.
  public mutating func begin(_ relay: RelayURL, rule: Rule = .held, now: Instant) -> ConnectionHold? {
    if rule == .held, let hold = hold(on: relay, now: now) { return hold }
    var line = lines[relay] ?? Line()
    line.hasPass = false
    line.running += 1
    lines[relay] = line
    return nil
  }

  /// Until when nobody connects to the relay. Nil: one more connection is fine.
  public func hold(on relay: RelayURL, now: Instant) -> ConnectionHold? {
    guard let line = lines[relay] else { return nil }
    if let until = line.refusedUntil, now < until { return ConnectionHold(until: until, reason: .refused) }
    let free = max(line.fullAt, now) + Self.oneMoreEvery * (line.running + 1 - Self.saved)
    return free > now && !line.hasPass ? ConnectionHold(until: free, reason: .floor) : nil
  }

  /// An attempt that `begin` let through opened, or came to its end without opening.
  public mutating func ended(_ relay: RelayURL, reached: Bool, now: Instant) {
    guard var line = lines[relay] else { return }
    line.running = max(0, line.running - 1)
    // What went past the floor does not make the next wait longer than a minute.
    if reached { line.fullAt = min(max(line.fullAt, now) + Self.oneMoreEvery, now + Self.oneMoreEvery * Self.saved) }
    lines[relay] = line
  }

  /// The relay said that it wants fewer connections: how long it is left alone. As long as it said itself, within
  /// bounds, else twice as long each time. A relay that says "at once" again and again is not taken at its word.
  public mutating func refused(_ relay: RelayURL, retryAfter: Interval?, now: Instant) -> Interval {
    var line = lines[relay] ?? Line()
    // Two accounts that were turned away together were turned away once.
    if let until = line.refusedUntil, now < until, retryAfter == nil { return until - now }
    let doubled = Int64(1) << Int64(min(line.refusals, 10))
    line.refusals += 1
    let wait =
      retryAfter.map { max($0, min(.seconds(doubled), Self.firstRefusalWait)) } ?? Self.firstRefusalWait * doubled
    let bounded = min(wait, Self.longestRefusalWait)
    // Another account's connection may have heard of a longer one.
    let until = max(line.refusedUntil ?? now, now + bounded)
    line.refusedUntil = until
    lines[relay] = line
    return until - now
  }

  /// A connection was open for a while and the relay answered on it: it takes this device again.
  public mutating func provedHealthy(_ relay: RelayURL) {
    lines[relay]?.refusals = 0
    lines[relay]?.refusedUntil = nil
  }

  /// The user pulled: the next connection to the relay may pass the floor, once a minute. A relay that refuses is left
  /// alone all the same.
  public mutating func pass(_ relay: RelayURL, now: Instant) -> Bool {
    var line = lines[relay] ?? Line()
    if let until = line.refusedUntil, now < until { return false }
    if let last = line.passedAt, now - last < Self.passEvery { return false }
    (line.passedAt, line.hasPass) = (now, true)
    lines[relay] = line
    return true
  }
}
