import AstrenzaCore
import Foundation
import NostrKit
import RelayCore

// Executing session commands.
extension RelayPool {
  func execute(_ command: SessionCommand, key: SessionKey, incarnation: Int) {
    switch command {
    case .open: openSocket(key, incarnation: incarnation)
    case .close(let code): closeSocket(key, code: code)
    case .send(let message): send(message, on: key)
    case .sendPing:
      slots[key]?.connection?.sendPing()
      emit(.connection(key, .pingSent))
    case .schedule(let timer, let deadline):
      timers.schedule(.session(key, incarnation: incarnation, timer), at: deadline)
    case .cancel(let timer): timers.cancel(.session(key, incarnation: incarnation, timer))
    case .event(let id, let event): pipeline.enqueue(.event(key, id, event))
    default: report(command, key: key, incarnation: incarnation)
    }
  }

  /// What a request received or how it stands, as the pool reports it.
  private static func requestEvent(_ command: SessionCommand, key: SessionKey) -> PoolEvent? {
    switch command {
    case .caughtUp(let id, let end): .caughtUp(key, id, end)
    case .streamServed(let id, let hints): .streamServed(key, id, hints)
    case .streamInterrupted(let id, let reason): .streamInterrupted(key, id, reason)
    case .finished(let id, let outcome): .finished(key, id, outcome)
    case .rateLimited(let id, let limit): .rateLimited(key, id, limit)
    case .closedAndRetried(let id, let reason): .closedAndRetried(key, id, reason)
    default: nil
    }
  }

  private func report(_ command: SessionCommand, key: SessionKey, incarnation: Int) {
    switch command {
    case .caughtUp, .streamServed, .streamInterrupted, .finished, .rateLimited, .closedAndRetried:
      if case .finished(let id, _) = command { isOver(.messages(id), on: key) }
      if let event = Self.requestEvent(command, key: key) { emit(event) }
    case .diagnostic(let diagnostic): emit(.diagnostic(key, diagnostic))
    case .persistLearned(let learned):
      let mapping = clockMapping(environment.monotonicClock, environment.wallClock)
      pipeline.enqueue(.persist(key.relay, PersistedLearnedLimits(learned, mapping: mapping)))
    case .health(let health): healthChanged(health, key: key)
    case .published(let id, let accepted, let reason):
      isOver(.message(id), on: key)
      emit(.published(key, id, accepted: accepted, reason: reason))
    default: authCommand(command, key: key, incarnation: incarnation)
    }
  }

  // MARK: - Sockets

  private func openSocket(_ key: SessionKey, incarnation: Int) {
    guard let slot = slots[key] else { return }
    // The machine opens only after the previous socket closed; a leftover one is closed so it cannot linger.
    slot.connection?.close(code: ConnectionMachine.normalCloseCode)
    let generation = slot.generation + 1
    slots[key]?.generation = generation
    slots[key]?.connection = nil
    guard let url = URL(string: key.relay.string) else {
      feed(.closed(code: nil), to: key, incarnation: incarnation)
      return
    }
    guard mayConnect(key, incarnation: incarnation) else { return }
    let request = WebSocketRequest(
      url: url, userAgent: configuration.userAgent, maximumMessageSize: configuration.maximumMessageSize)
    let connection = environment.transport.connect(request) { [weak self] event in
      await self?.transportEvent(event, key: key, incarnation: incarnation, generation: generation)
    }
    slots[key]?.connection = connection
    emit(.connection(key, .opening))
  }

  private func closeSocket(_ key: SessionKey, code: Int) {
    guard let slot = slots[key] else { return }
    attemptEnded(key, reached: false)
    slots[key]?.generation = slot.generation + 1
    slots[key]?.connection = nil
    slot.connection?.close(code: code)
    emit(.connection(key, .closedByClient(code: code)))
  }

  private func send(_ message: ClientMessage, on key: SessionKey) {
    guard let connection = slots[key]?.connection, let bytes = try? message.encoded(),
      let text = String(validating: bytes, as: UTF8.self)
    else { return }
    connection.send(text)
    countSent(bytes, on: key)
  }

  /// A socket's event, back to the session it belongs to, only while that socket is the session's current one.
  func transportEvent(_ event: TransportEvent, key: SessionKey, incarnation: Int, generation: Int) {
    let isCurrent = slots[key].map { $0.incarnation == incarnation && $0.generation == generation } ?? false
    count(event, on: key, isCurrent: isCurrent)
    guard isCurrent else {
      staleFrames += 1
      return
    }
    switch event {
    case .opened:
      attemptEnded(key, reached: true)
      emit(.connection(key, .opened))
      feed(.opened, to: key, incarnation: incarnation)
    case .message(let bytes):
      do {
        feed(.received(try RelayMessage(json: bytes)), to: key, incarnation: incarnation)
      } catch {
        emit(.connection(key, .undecodableFrame(error)))
      }
    case .pong:
      emit(.connection(key, .pong))
      feed(.pong, to: key, incarnation: incarnation)
    case .closed(let end):
      attemptEnded(key, reached: end.isFromRelay)
      slots[key]?.generation = generation + 1
      slots[key]?.connection = nil
      emit(.connection(key, .closedByRelay(code: end.code)))
      feed(closed(end, by: key.relay), to: key, incarnation: incarnation)
    }
  }

  // MARK: - Health and the outage rule

  private func healthChanged(_ health: ConnectionHealth, key: SessionKey) {
    emit(.health(key, health))
    if health == .healthy { ledger.provedHealthy(key.relay) }
    guard case .failing(let isFailing) = health else { return }
    let wasFailing = !(failingAccounts[key.relay]?.isEmpty ?? true)
    if isFailing {
      failingAccounts[key.relay, default: []].insert(key.account)
    } else {
      failingAccounts[key.relay]?.remove(key.account)
    }
    let relayFailing = !(failingAccounts[key.relay]?.isEmpty ?? true)
    guard relayFailing != wasFailing else { return }
    runOutage(outage.handle(.relayFailing(key.relay, relayFailing), now: now))
  }

  /// The outage rule asks whether the relay is open, whichever account's connection it is.
  func noteOpen(_ relay: RelayURL) {
    let isOpen = slots.contains { $0.key.relay == relay && $0.value.session.connection.isOpen }
    guard isOpen != outage.open.contains(relay) else { return }
    runOutage(outage.handle(.relayOpen(relay, isOpen), now: now))
  }

  func runOutage(_ commands: [PoolOutageMachine.Command]) {
    for command in commands {
      switch command {
      case .outageBegan: emit(.outage(true))
      case .outageEnded: emit(.outage(false))
      case .schedule(let deadline): timers.schedule(.outage, at: deadline)
      case .cancelTimer: timers.cancel(.outage)
      case .resetBackoff(let relays):
        for key in slots.keys.sorted() where relays.contains(key.relay) { feed(.resetBackoff, to: key) }
      }
    }
  }

  // MARK: - NIP-11

  /// Fetches a relay's NIP-11 document once (again on a later foreground, or when asked to, if it failed). It may arrive
  /// after requests started; the request machine and pagers handle limits that change late.
  public func fetchInformation(_ relay: RelayURL) {
    guard information[relay] == nil, fetchingInformation.insert(relay).inserted else { return }
    let fetcher = environment.informationFetcher
    track { [weak self] in
      let document = try? await fetcher.fetch(relay)
      await self?.informationArrived(document, relay: relay)
    }
  }

  private func informationArrived(_ document: RelayInformationDocument?, relay: RelayURL) {
    fetchingInformation.remove(relay)
    emit(.information(relay, document))
    guard let document else { return }
    information[relay] = document
    for key in slots.keys.sorted() where key.relay == relay {
      feed(.information(RelayInformation(document: document)), to: key)
    }
  }
}
