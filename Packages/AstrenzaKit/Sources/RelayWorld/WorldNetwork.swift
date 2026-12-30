import AstrenzaCore
import NostrKit
import RelayCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  // A network that comes and goes.
  extension World {
    /// The relay answers this instead of opening a connection, until it is told otherwise (nil).
    public mutating func setRefusal(_ refusal: ConnectionEnd?, relay: RelayURL) {
      setups[relay]?.refusal = refusal
    }

    /// Connections to the relay come to nothing from now on, and nobody says so.
    public mutating func setHanging(_ hangs: Bool, relay: RelayURL) {
      setups[relay]?.hangs = hangs
    }

    /// Nothing passes through the relay's present connection any more, and nobody says so.
    public mutating func socketDies(_ relay: RelayURL) {
      deadSockets[relay] = generation[relay, default: 0]
    }

    func isDead(_ relay: RelayURL) -> Bool { deadSockets[relay] == generation[relay, default: 0] }

    /// The path goes away or comes back, for the sessions and for the home sync.
    public mutating func setPath(available: Bool) {
      broadcast(.networkPath(available: available))
      if sync != nil { syncInput(.networkPath(available: available)) }
    }

    // MARK: - Connections, as the pool makes them

    mutating func connect(_ relay: RelayURL) {
      if let hold = ledger.begin(relay, now: clock.now) {
        log(relay, "held back \(hold.reason) until \(hold.until)")
        input(.heldBack(hold), to: relay)
        return
      }
      attempting.insert(relay)
      generation[relay, default: 0] += 1
      log(relay, "open")
      guard let setup = setups[relay], !setup.hangs else { return }
      let refusal = setup.refusal ?? (setup.unreachable ? ConnectionEnd() : nil)
      enqueue(refusal.map(WorldMessage.closed) ?? .opened, relay: relay, direction: "in")
    }

    mutating func attemptEnded(_ relay: RelayURL, reached: Bool) {
      guard attempting.remove(relay) != nil else { return }
      ledger.ended(relay, reached: reached, now: clock.now)
    }

    mutating func closed(_ end: ConnectionEnd, by relay: RelayURL) {
      attemptEnded(relay, reached: end.isFromRelay)
      transportOpen.remove(relay)
      fakes[relay]?.disconnect()
      log(relay, "closed \(end.code.map(String.init) ?? "-")\(end.status.map { " HTTP \($0)" } ?? "")")
      let refused = end.isRefusal ? ledger.refused(relay, retryAfter: end.retryAfter, now: clock.now) : nil
      input(.closed(end, refusedUntil: refused.map { clock.now + $0 }), to: relay)
    }
  }
#endif
