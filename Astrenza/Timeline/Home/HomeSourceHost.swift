/// What a home source takes from the app that shows it, so the source itself reads no display or app state: the frames
/// that tick it and the clock of their timestamps. The app's models pass `HomeSourceHost.display()`.
@MainActor
struct HomeSourceHost {
  /// Ticks the source once per display frame between `start()` and `stop()`.
  var frames: any TimelineFrameDriver
  /// The time base of the frames' timestamps: the source's time until its first tick.
  var clock: () -> Double
}
