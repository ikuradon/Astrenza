/// How far a finger has pulled a list down, and whether lifting it now refreshes (docs/spec.md, "A pull"): from the
/// threshold on, and again until the list was let back a little above it. Without that room a finger that trembles at
/// the threshold would be told of it again and again.
public struct PullReach: Hashable, Sendable {
  /// How far the first row stands below its place then, in points.
  public static let threshold = 84.0
  private static let room = 5.0

  /// What the finger is told of.
  public enum Passed: Hashable, Sendable {
    /// Lifted from here on, the list refreshes.
    case threshold
    /// From here on it does not any more.
    case back
  }

  public private(set) var refreshes = false

  public init() {}

  /// The finger holds the list `distance` below its place.
  public mutating func pull(to distance: Double) -> Passed? {
    let was = refreshes
    refreshes = distance >= (was ? Self.threshold - Self.room : Self.threshold)
    return refreshes == was ? nil : refreshes ? .threshold : .back
  }
}
