#if DEBUG
  import Foundation
  import OSLog
  import QuartzCore
  import TimelineSources

  /// Debug builds only, with the launch argument `-HomeWindowTimingLog YES`: how long Home's window read around the
  /// saved post took (decision 0005, "Restore is an anchor plus a window read around it"), how long its rows took to
  /// apply, and the next display frame after that, logged once per build. The measure of a launch with 500 posts above
  /// the saved one is taken by hand on a device, as smoothness is: a simulator's store and frame timing say nothing
  /// about a phone's. Not a signpost: the line carries the window's sizes, so one log read shows what was measured.
  @MainActor
  final class HomeWindowTiming: NSObject {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "HomeWindowTimingLog") }
    private static let log = Logger(subsystem: "Astrenza", category: "HomeWindowTiming")

    private let started: CFTimeInterval
    private let read: CFTimeInterval
    private let filled: CFTimeInterval
    private let window: HomeStoreWindow
    private var link: CADisplayLink?

    private init(started: CFTimeInterval, read: CFTimeInterval, window: HomeStoreWindow) {
      self.started = started
      self.read = read
      filled = CACurrentMediaTime()
      self.window = window
    }

    /// The read started at `started` and returned `window` at `read`; its rows applied just now. The display link holds
    /// the measure until its first frame.
    static func applied(started: CFTimeInterval, read: CFTimeInterval, window: HomeStoreWindow) {
      guard enabled else { return }
      let timing = HomeWindowTiming(started: started, read: read, window: window)
      let link = CADisplayLink(target: timing, selector: #selector(frame(_:)))
      timing.link = link
      link.add(to: .main, forMode: .common)
    }

    @objc private func frame(_ link: CADisplayLink) {
      link.invalidate()
      self.link = nil
      let milliseconds = { (seconds: CFTimeInterval) in Int(((seconds - self.started) * 1_000).rounded()) }
      let (read, applied, frame) = (milliseconds(self.read), milliseconds(filled), milliseconds(link.timestamp))
      let (newest, around, span) = (window.read.newest.count, window.read.around.count, window.read.spanTotal)
      let times = "read \(read) ms, applied \(applied) ms, next frame \(frame) ms"
      let sizes = "newest page \(newest), around \(around), span \(span)"
      Self.log.notice("home window: \(times, privacy: .public); \(sizes, privacy: .public)")
    }
  }
#endif
