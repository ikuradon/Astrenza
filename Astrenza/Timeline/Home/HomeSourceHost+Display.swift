extension HomeSourceHost {
  /// A list on screen: ticked by the display link, on its clock.
  static func display() -> HomeSourceHost {
    HomeSourceHost(frames: DisplayLinkFrameDriver(), clock: DisplayLinkFrameDriver.now)
  }
}
