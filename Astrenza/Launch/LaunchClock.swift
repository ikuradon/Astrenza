import Foundation
import QuartzCore

/// When the user opened the app, so that a start can say how long it took. Only what is known is said.
///
/// iOS may make an app's process ahead of time. It then loads the libraries and stops before any code of the app runs,
/// until the app is opened ("About the app launch sequence" in Apple's documentation). So the first code of the app
/// runs a moment after the process was made, or, after such a head start, when the app was opened.
@MainActor
enum LaunchClock {
  /// On the clock of `CACurrentMediaTime`; nil: nobody can say. Set here, or by a test.
  static var opened: Double?
  private static var began: Double?

  /// The first code of the app calls it.
  static func begin() {
    let now = CACurrentMediaTime()
    began = now
    opened = processBegan.flatMap { moment(after: Date().timeIntervalSince($0), at: now) }
  }

  /// `gap`: from the process's beginning to the app's first code, at `now`. Longer than a second or two is no start:
  /// iOS ends an app that takes twenty. Between the two, or with a clock that was set meanwhile, both may be.
  nonisolated static func moment(after gap: Double, at now: Double) -> Double? {
    if (0..<2).contains(gap) { return now - gap }
    return gap >= 20 ? now : nil
  }

  /// How long ago the app was opened, at `time`.
  static func seconds(at time: Double) -> Double? {
    #if DEBUG
      if let told { return told }
    #endif
    return opened.map { time - $0 }
  }

  #if DEBUG
    /// What a test says instead (`LaunchFixture`).
    static var told: Double?
  #endif

  /// The first screen is made. Had the process been stopped after its first code, all would be wrong.
  static func screenComes(at time: Double) {
    if let began, time - began < 2 { return }
    opened = nil
  }

  private static var processBegan: Date? {
    var (info, size) = (kinfo_proc(), MemoryLayout<kinfo_proc>.stride)
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let began = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: Double(began.tv_sec) + Double(began.tv_usec) / 1_000_000)
  }
}
