import RelayCore
import SyncCore

// Observing the shell: its state, as a stream.

extension Sync {
  /// The current state, then every new one.
  public func states() -> AsyncStream<SyncState> {
    let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self, bufferingPolicy: .bufferingNewest(1))
    nextSubscriber += 1
    let number = nextSubscriber
    subscribers[number] = continuation
    continuation.yield(state)
    continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(number) } }
    return stream
  }

  private func unsubscribe(_ number: Int) {
    subscribers[number] = nil
  }

  func note(_ note: SyncNote) {
    state.notes.append(note)
    if state.notes.count > SyncState.noteLimit { state.notes.removeFirst(state.notes.count - SyncState.noteLimit) }
  }

  func updateRelay(_ relay: RelayURL, _ change: (inout RelayDiagnostics) -> Void) {
    change(&state.relays[relay, default: RelayDiagnostics()])
  }

  func publish() {
    if let machine {
      let report = machine.homeGaps(unixNow: unixNow)
      state.gaps = report.rows
      state.authorsWithGaps = report.missing.count
      state.unreachableGaps = report.unreachableRanges
      state.homeFloor = machine.homeFloor
      state.meteredPath = machine.meteredPath
      showDegraded(machine)
    }
    state.resuming = machine?.isResuming ?? false
    state.fillingGap = machine?.isFillingGap ?? false
    for continuation in subscribers.values { continuation.yield(state) }
    wakeRefreshWaiters()
  }
}
