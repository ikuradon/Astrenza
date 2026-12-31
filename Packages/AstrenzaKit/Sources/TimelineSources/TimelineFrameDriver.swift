/// Calls a source's tick once per display frame, with the frame's time, while the source runs. The app's driver is the
/// display link (`DisplayLinkFrameDriver`); frame-stepped tests call the tick themselves and never start one.
@MainActor
public protocol TimelineFrameDriver: AnyObject {
  /// Starts calling `tick`; a driver that runs already ignores the call.
  func start(_ tick: @escaping @MainActor (Double) -> Void)
  /// Stops calling the tick; a driver that does not run ignores the call.
  func stop()
  /// Nothing happens (`FrameRest`): about ten frames a second are enough. False again: the next tick comes with the next
  /// frame of the display.
  var isResting: Bool { get set }
}

/// Lets the frames of a list go slow while nothing happens, and brings them back at once when something does
/// (decision 0018). Slow instead of stopped: something that nobody told it of waits a tenth of a second, and is not lost.
@MainActor
public final class FrameRest {
  /// This many ticks in a row that found nothing to do, half a second of them, and the frames rest: a reader who swipes
  /// on, or posts that come one after the other, find them at full speed.
  public nonisolated static let quietTicks = 30

  private let frames: any TimelineFrameDriver
  private var quiet = 0

  public init(_ frames: any TimelineFrameDriver) { self.frames = frames }

  /// Something happens or is about to: every frame counts from the next one on.
  public func wake() {
    quiet = 0
    if frames.isResting { frames.isResting = false }
  }

  /// The end of a tick. `isIdle`: it found nothing to do, and what it serves stands still.
  public func ticked(isIdle: Bool) {
    guard isIdle else { return wake() }
    guard quiet < Self.quietTicks else { return }
    quiet += 1
    if quiet == Self.quietTicks { frames.isResting = true }
  }
}
