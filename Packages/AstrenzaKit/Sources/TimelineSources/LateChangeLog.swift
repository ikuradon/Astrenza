/// What happened to each tagged late change: when it arrived, whether it ever waited on screen, and how it ended.
public struct LateChangeLog: Sendable, Equatable {
  public enum Reason: String, Sendable, Codable {
    /// Its position was off screen (at once, or after it left the screen).
    case offScreen
    /// The user asked to see it (indicator tap, pull-to-refresh) while its position was on screen.
    case shownByUser
    /// No list was attached (a relaunch replay).
    case noList
    /// Its row was gone.
    case dropped
  }

  public struct Entry: Sendable, Equatable {
    public let request: Int
    let position: TimelineLatePosition
    public let queuedAt: Double
    /// Judged on screen at least once (it waited under R11).
    public internal(set) var waitedOnScreen = false
    public internal(set) var endedAt: Double?
    public internal(set) var reason: Reason?
  }

  public private(set) var entries: [Entry] = []

  public func entry(_ request: Int) -> Entry? { entries.first { $0.request == request } }

  mutating func queued(request: Int?, position: TimelineLatePosition, time: Double) {
    guard let request else { return }
    entries.append(Entry(request: request, position: position, queuedAt: time))
  }

  mutating func waited(request: Int?) {
    guard let index = entries.firstIndex(where: { $0.request == request }) else { return }
    entries[index].waitedOnScreen = true
  }

  mutating func ended(request: Int?, reason: Reason, time: Double) {
    guard let index = entries.firstIndex(where: { $0.request == request }) else { return }
    entries[index].endedAt = time
    entries[index].reason = reason
  }
}
