/// Why a gap row's load failed or stalled, as the row says it (decision 0002, UX-3): the app maps the sync's stop to
/// it, and the real-data replay's trace records it.
public enum HomeGapFailure: String, Codable, Sendable, CaseIterable {
  /// The network path is down.
  case noConnection
  /// The app went to the background.
  case background
  /// A relay's connection went away.
  case unreachable
  /// A relay did not answer in time.
  case silent
  /// A relay asks to sign in.
  case auth
  /// A relay refused the request, or cannot serve it.
  case refused
  /// One second holds more posts than a page.
  case saturated
  /// The load stopped before it had everything (its pages ran out, or the plan changed).
  case incomplete
}
