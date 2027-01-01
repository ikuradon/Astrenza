/// What a tap on the tab that is shown does with the list on its first screen (docs/spec.md, "Tabs"): to its top, and at
/// the top back to where the reader was.
///
/// iOS takes the list to its top itself, and comes back from a pushed screen. It says neither to the list, so the tab does.
@MainActor
protocol ListOfTab: AnyObject {
  /// Before iOS moves anything.
  func tabTapped()
}

@MainActor
final class TabTaps {
  weak var list: (any ListOfTab)?
}
