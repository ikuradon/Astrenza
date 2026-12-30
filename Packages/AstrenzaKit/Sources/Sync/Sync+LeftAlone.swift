import AstrenzaCore
import NostrKit
import RelayCore
import SyncCore

// The relays nobody asks for now, with the end of that as a wall time, for relay diagnostics.
extension Sync {
  func showLeftAlone(_ machine: SyncMachine) {
    for relay in state.relays.keys {
      let degraded = machine.degraded[relay].map(wallTime)
      if state.relays[relay]?.degradedUntil != degraded { state.relays[relay]?.degradedUntil = degraded }
      let refused = refusedUntil(relay, machine).map(wallTime)
      if state.relays[relay]?.refusedUntil != refused { state.relays[relay]?.refusedUntil = refused }
    }
    for relay in machine.degraded.keys where state.relays[relay] == nil {
      updateRelay(relay) { $0.degradedUntil = machine.degraded[relay].map(wallTime) }
    }
  }

  /// Also of a relay no plan is about, or of one that stays planned since its people have no other.
  private func refusedUntil(_ relay: RelayURL, _ machine: SyncMachine) -> Instant? {
    if let until = machine.refusing[relay] { return until }
    guard let hold = state.relays[relay]?.hold, hold.reason == .refused, hold.until > now else { return nil }
    return hold.until
  }

  private func wallTime(_ instant: Instant) -> Int64 { unixNow + (instant - now).milliseconds / 1000 }
}
