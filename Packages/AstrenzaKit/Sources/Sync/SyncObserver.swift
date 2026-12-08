import Observation

/// The sync state on the main actor for SwiftUI (plan 4.1: view models are `@MainActor @Observable`). It follows one
/// `Sync` until `stop()` or until it is released.
@MainActor @Observable
public final class SyncObserver {
  public private(set) var state = SyncState()
  /// States received so far (tests wait on it).
  public private(set) var updates = 0
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var waiters: [Waiter] = []
  @ObservationIgnored private var nextWaiter = 0

  private struct Waiter {
    let id: Int
    let condition: (SyncState) -> Bool
    let continuation: CheckedContinuation<Void, Never>
  }

  public init() {}

  /// Follows the sync's states from now on (its current state first).
  public func follow(_ sync: Sync) {
    task?.cancel()
    task = Task { [weak self] in
      for await state in await sync.states() {
        guard let self else { return }
        self.apply(state)
      }
    }
  }

  public func stop() {
    task?.cancel()
    task = nil
  }

  private func apply(_ state: SyncState) {
    self.state = state
    updates += 1
    let ready = waiters.filter { $0.condition(state) }
    waiters.removeAll { $0.condition(state) }
    for waiter in ready { waiter.continuation.resume() }
  }

  /// Returns once the observed state meets the condition (at once if it does already), or once the task is cancelled.
  public func wait(until condition: @escaping (SyncState) -> Bool) async {
    guard !condition(state) else { return }
    let id = nextWaiter
    nextWaiter += 1
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume()
        } else {
          waiters.append(Waiter(id: id, condition: condition, continuation: continuation))
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancelWaiter(id) }
    }
  }

  private func cancelWaiter(_ id: Int) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
    waiters.remove(at: index).continuation.resume()
  }
}
