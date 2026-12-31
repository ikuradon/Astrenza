import ResolverCore

/// What a home source takes from the app that shows it, so the source itself reads no display or app state: the frames
/// that tick it, the clock of their timestamps, the app's picture cache and one layout constant a mutant uses. The app's
/// models pass `HomeSourceHost.display()`.
@MainActor
public struct HomeSourceHost {
  /// Ticks the source once per display frame between `start()` and `stop()`.
  var frames: any TimelineFrameDriver
  /// The time base of the frames' timestamps: the source's time until its first tick.
  var clock: () -> Double
  /// Whether a picture is ready to draw: the resolvers fetch only what is not.
  var pictureReady: (String, ImageUse) -> Bool
  /// The height of a row's name line: what the `resolveGrowsRow` mutant grows a resolved row by.
  var nameLineHeight: Double
  var pulls: PullHost
  /// Whether posts are taken in with what their content warning covers open: asked in every tick, since it can change
  /// while a list is there.
  var opensWarnings: @MainActor () -> Bool

  public init(
    frames: any TimelineFrameDriver, clock: @escaping () -> Double, pictureReady: @escaping (String, ImageUse) -> Bool,
    nameLineHeight: Double, pulls: PullHost = PullHost(), opensWarnings: @escaping @MainActor () -> Bool = { false }
  ) {
    self.frames = frames
    self.clock = clock
    self.pictureReady = pictureReady
    self.nameLineHeight = nameLineHeight
    self.pulls = pulls
    self.opensWarnings = opensWarnings
  }
}
