import TimelineSources

extension HomeSourceHost {
  /// A list on screen: ticked by the display link, on its clock, with the pictures of the app's image cache
  /// (`ResolverDisplay`) and the rows' layout (`TimelineLayoutPolicy`).
  static func display(pulls: PullHost = PullHost()) -> HomeSourceHost {
    HomeSourceHost(
      frames: DisplayLinkFrameDriver(), clock: DisplayLinkFrameDriver.now,
      pictureReady: { ResolverDisplay.shared.image($0, $1) != nil },
      nameLineHeight: Double(TimelineLayoutPolicy.nameLineHeight), pulls: pulls,
      opensWarnings: { AppPreferences.shared.opensWarnings })
  }
}
