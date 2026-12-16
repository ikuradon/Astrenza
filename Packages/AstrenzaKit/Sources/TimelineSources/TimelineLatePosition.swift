import TimelineRows

/// The position of a late insert or removal (R11), which the list judges on or off screen.
public enum TimelineLatePosition: Hashable, Sendable {
  /// The boundary right below a row (a late insert).
  case below(TimelineRowID)
  /// A row (a late removal).
  case row(TimelineRowID)
  /// The boundary above the first row (a late insert retargeted there).
  case top

  /// The row the position depends on (`nil` for the top, which always exists).
  public var rowID: TimelineRowID? {
    switch self {
    case .below(let id), .row(let id): id
    case .top: nil
    }
  }
}
