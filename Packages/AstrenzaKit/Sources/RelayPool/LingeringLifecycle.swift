import Foundation
import Synchronization

/// The app's lifecycle with the moment after the app is left (docs/spec.md, "Relays and data"): the connections stay for
/// `stay` in time asked of the system, so a look at another app opens none of them anew. Then, or when the system wants
/// its time back, they close.
///
/// One for the process: everything that has a connection leaves and comes back together. It moves on the main queue only,
/// inside the notification itself: later it could be too late to ask for time. So a background followed by a foreground is
/// never reordered, and nothing posted after `subscribe()` returned is lost. The snapshot reads the app's state and the
/// number of the last change in one turn there, so no change can fall between the two reads.
public final class LingeringLifecycle: ApplicationLifecycleSource {
  /// Asks for time to run on in the background until the returned closure is called; nil: there is none. `expired` is
  /// called when the system wants it back first.
  public typealias Time =
    @MainActor @Sendable (_ expired: @escaping @MainActor @Sendable () -> Void) -> (
      @MainActor @Sendable () -> Void
    )?

  public static let stay: Duration = .seconds(15)
  /// The app is suspended when its time ends, so the connections get this long to close.
  static let closing: Duration = .seconds(1)

  private struct Followers {
    /// How often the app moved.
    var moves = 0
    var last = 0
    var streams: [Int: AsyncStream<LifecycleChange>.Continuation] = [:]
  }

  private let followers = Mutex(Followers())
  private let isForeground: @MainActor @Sendable () -> Bool
  private let time: Time
  private let wait: @Sendable (Duration) async throws -> Void
  /// The stay that runs: what ends its time, and what ends it when it is over.
  @MainActor private var stay: (end: @MainActor @Sendable () -> Void, clock: Task<Void, Never>)?

  @MainActor
  public init(
    center: NotificationCenter = .default, background: Notification.Name, foreground: Notification.Name,
    isForeground: @escaping @MainActor @Sendable () -> Bool, time: @escaping Time,
    wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.isForeground = isForeground
    self.time = time
    self.wait = wait
    // They live as long as the process, like the one that owns this.
    center.addObserver(forName: background, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.left() }
    }
    center.addObserver(forName: foreground, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.came() }
    }
  }

  public func subscribe() -> LifecycleSubscription {
    let (changes, stream) = AsyncStream<LifecycleChange>.makeStream()
    let number = followers.withLock { followers in
      followers.last += 1
      followers.streams[followers.last] = stream
      return followers.last
    }
    stream.onTermination = { [weak self] _ in self?.followers.withLock { $0.streams[number] = nil } }
    return LifecycleSubscription(changes: changes) { @MainActor [self] in
      LifecycleSnapshot(place: place, after: followers.withLock { $0.moves })
    }
  }

  @MainActor private var place: AppPlace {
    if isForeground() { .front } else if stay != nil { .leaving } else { .away }
  }

  @MainActor private func left() {
    guard stay == nil else { return }
    guard let end = time({ [weak self] in self?.isOver() }) else { return tell(.away) }
    let clock = Task { [weak self, wait] in
      guard (try? await wait(Self.stay)) != nil, !Task.isCancelled else { return }
      self?.isOver()
    }
    stay = (end, clock)
    tell(.leaving)
  }

  @MainActor private func isOver() {
    guard let stay else { return }
    stay.clock.cancel()
    self.stay = nil
    tell(.away)
    Task { [wait] in
      try? await wait(Self.closing)
      stay.end()
    }
  }

  @MainActor private func came() {
    stay?.clock.cancel()
    stay?.end()
    stay = nil
    tell(.front)
  }

  private func tell(_ place: AppPlace) {
    followers.withLock { followers in
      followers.moves += 1
      for stream in followers.streams.values { stream.yield(LifecycleChange(number: followers.moves, place: place)) }
    }
  }
}

#if canImport(UIKit)
  import UIKit

  extension LingeringLifecycle {
    /// The app's own, with the time iOS gives one that was left: some 30 seconds.
    @MainActor
    public static func system() -> LingeringLifecycle {
      LingeringLifecycle(
        background: UIApplication.didEnterBackgroundNotification,
        foreground: UIApplication.willEnterForegroundNotification,
        isForeground: { UIApplication.shared.applicationState != .background }, time: backgroundTask)
    }

    @MainActor
    private static func backgroundTask(
      _ expired: @escaping @MainActor @Sendable () -> Void
    ) -> (@MainActor @Sendable () -> Void)? {
      let task = UIApplication.shared.beginBackgroundTask(withName: "Connections stay", expirationHandler: expired)
      guard task != .invalid else { return nil }
      return { UIApplication.shared.endBackgroundTask(task) }
    }
  }
#endif
