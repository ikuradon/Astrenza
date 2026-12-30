import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  // The world as the shell of the outbox machine: every relay has its session already, so a send never lacks a socket,
  // and what the machine stores is nowhere but in it.
  extension World {
    /// Takes events the account signed, all at once, for these relays.
    public mutating func post(_ events: [Event], to relays: [RelayURL]) {
      for event in events {
        outbox(
          .added(
            OutboxEntry(
              event: event, createdAt: unixNow, relays: relays.map { OutboxRelay(relay: $0) }, isPlanned: true)))
      }
    }

    /// An input from the app to the outbox machine.
    public mutating func outbox(_ input: OutboxMachine.Input) {
      deferred.append(.outbox(input))
      runDeferred()
    }

    mutating func noteOutboxStatus(_ relay: RelayURL, _ status: RelayStatus) {
      guard outbox.busyRelays.contains(relay), outboxStatus[relay] != status else { return }
      outboxStatus[relay] = status
      deferred.append(.outbox(standing(relay, status)))
    }

    private func standing(_ relay: RelayURL, _ status: RelayStatus) -> OutboxMachine.Input {
      if let hold = status.hold, hold.until > clock.now { return .heldBack(relay, hold) }
      return .status(relay, status.link, asksUser: status.authQuestionOpen)
    }

    mutating func runOutbox(_ input: OutboxMachine.Input) {
      if case .answered(let relay, let id, accepted: true, _) = input {
        taken[relay, default: []].append((id, clock.now))
      }
      for command in outbox.handle(input, now: clock.now, unixTime: unixNow) {
        switch command {
        case .send(let id, let relay):
          guard let event = outbox.entries[id]?.event else { continue }
          self.input(.publish(event), to: relay)
          guard let session = sessions[relay] else { continue }
          let status = RelayStatus(session)
          outboxStatus[relay] = status
          deferred.append(.outbox(standing(relay, status)))
        case .withdraw(let id, let relay): self.input(.withdraw(id), to: relay)
        case .scheduleTimer(let at): clock.schedule(.outbox, at: at)
        case .cancelTimer: clock.cancel(.outbox)
        case .plan, .save, .finished: continue
        }
      }
    }
  }
#endif
