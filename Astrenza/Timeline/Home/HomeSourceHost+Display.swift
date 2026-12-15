extension HomeSourceHost {
  /// A list on screen: ticked by the display link, on its clock, with the pictures of the app's image cache
  /// (`ResolverDisplay`).
  static func display() -> HomeSourceHost {
    HomeSourceHost(
      frames: DisplayLinkFrameDriver(), clock: DisplayLinkFrameDriver.now,
      pictureReady: { ResolverDisplay.shared.image($0, $1) != nil })
  }
}
