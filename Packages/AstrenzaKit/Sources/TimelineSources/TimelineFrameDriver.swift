/// Calls a source's tick once per display frame, with the frame's time, while the source runs. The app's driver is the
/// display link (`DisplayLinkFrameDriver`); frame-stepped tests call the tick themselves and never start one.
@MainActor
public protocol TimelineFrameDriver: AnyObject {
  /// Starts calling `tick`; a driver that runs already ignores the call.
  func start(_ tick: @escaping @MainActor (Double) -> Void)
  /// Stops calling the tick; a driver that does not run ignores the call.
  func stop()
}
