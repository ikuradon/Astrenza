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
      state.follow(machine, unixNow: unixNow)
      showLeftAlone(machine)
    } else {
      (state.resuming, state.fillingGap) = (false, false)
    }
    for continuation in subscribers.values { continuation.yield(state) }
    publishSide()
    wakeRefreshWaiters()
  }
}

extension SyncState {
  /// What the timeline of `machine` shows of it.
  mutating func follow(_ machine: SyncMachine, unixNow: Int64) {
    let missing = machine.homeGaps(unixNow: unixNow)
    let report = machine.shownGaps(of: missing)
    gaps = report.rows
    reachedGaps = machine.reachedRows(of: report)
    jumps = machine.jumps(in: report)
    ownFill = machine.ownFill
    authorsWithGaps = missing.missing.count
    unanswered = Dictionary(
      uniqueKeysWithValues: machine.unanswered.map { person in
        (person, machine.routes[person].flatMap { $0.source == .bootstrap ? nil : $0.relays } ?? [])
      })
    unreachableGaps = report.unreachableRanges
    homeFloor = machine.homeFloor
    meteredPath = machine.meteredPath
    paused = machine.pathAvailable ? (machine.foreground ? nil : .background) : .networkPathDown
    resuming = machine.isResuming
    resumingRelays = machine.resumingRelays
    fillingGap = machine.isFillingGap
  }
}
