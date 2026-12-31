import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  // Carrying out session commands and delivering queued messages.
  extension World {
    /// Virtual time 0 is this Unix time for events and AUTH signed inside a world.
    public static let epoch: Int64 = 1_700_000_000

    public var unixNow: Int64 { Self.epoch + clock.now.milliseconds / 1000 }

    mutating func execute(_ command: SessionCommand, relay: RelayURL) {
      switch command {
      case .open, .close, .sendPing: transport(command, relay: relay)
      case .send(let message): send(message, relay: relay)
      case .schedule(let timer, let at): clock.schedule(.session(relay, timer), at: at)
      case .cancel(let timer): clock.cancel(.session(relay, timer))
      case .event(let id, let event): received(event, for: id, relay: relay)
      case .caughtUp(let id, let end): records.requestTrail[id, default: []].append("caught-up \(end)")
      case .streamServed, .streamInterrupted, .rateLimited, .closedAndRetried: streamReport(command, relay: relay)
      case .finished(let id, let outcome): finished(id, outcome, relay: relay)
      default: record(command, relay: relay)
      }
    }

    /// Whether a stream is served, for the sync machine's live coverage (as the shell passes it on).
    private mutating func streamReport(_ command: SessionCommand, relay: RelayURL) {
      switch command {
      case .streamServed(let id, let hints):
        records.requestTrail[id, default: []].append("served")
        if Self.isSync(id) { deferred.append(.sync(.streamServed(relay, id, hints))) }
      case .streamInterrupted(let id, let reason):
        records.requestTrail[id, default: []].append("interrupted \(reason?.raw ?? "connection")")
        if Self.isSync(id) { deferred.append(.sync(.streamInterrupted(relay, id, reason))) }
      case .rateLimited(let id, let limit):
        records.requestTrail[id, default: []].append("rate-limited \(limit.wait)")
        if Self.isSync(id) { deferred.append(.sync(.rateLimited(relay, id, limit))) }
      case .closedAndRetried(let id, let reason):
        records.requestTrail[id, default: []].append("closed \(reason.raw), sent again")
        if Self.isSync(id) { deferred.append(.sync(.requestClosed(relay, id, reason))) }
      default: break
      }
    }

    private mutating func transport(_ command: SessionCommand, relay: RelayURL) {
      switch command {
      case .open: connect(relay)
      case .close(let code):
        log(relay, "close \(code)")
        attemptEnded(relay, reached: false)
        generation[relay, default: 0] += 1
        if transportOpen.remove(relay) != nil { fakes[relay]?.disconnect() }
      default:
        log(relay, "ping")
        if transportOpen.contains(relay) { enqueue(.pong, relay: relay, direction: "in") }
      }
    }

    private mutating func record(_ command: SessionCommand, relay: RelayURL) {
      switch command {
      case .diagnostic(let diagnostic):
        records.diagnostics[relay, default: []].append(diagnostic)
        if case .notice = diagnostic { records.noticesReceived[relay, default: 0] += 1 }
      case .persistLearned(let learned): records.learned[relay] = learned
      case .published(let id, let accepted, let reason):
        records.published[id, default: []].append(accepted)
        deferred.append(.outbox(.answered(relay, id, accepted: accepted, reason: reason)))
      case .health(let health):
        records.health[relay, default: []].append("\(clock.now.milliseconds) \(health)")
        if health == .healthy {
          ledger.provedHealthy(relay)
          checkHealthy(relay)
        }
      default: recordAuth(command, relay: relay)
      }
    }

    /// The simulated user and signer answer through the queue, like the shell would.
    private mutating func recordAuth(_ command: SessionCommand, relay: RelayURL) {
      switch command {
      case .askUserForAuth(let prompt):
        records.askedUser.append(relay)
        records.openPrompts.insert(prompt)
        let open = records.openPrompts.filter { $0.relay == relay }.count
        records.mostOpenPrompts[relay] = max(records.mostOpenPrompts[relay] ?? 0, open)
        // Nothing on this relay can complete while the question is open (SyncCore reports the same).
        for index in pagers.indices where pagers[index].relay == relay {
          deferred.append(.authPending(index))
        }
        if let answer = setups[relay]?.userAnswer {
          records.openPrompts.remove(prompt)
          enqueue(.input(.authAnswer(prompt, answer)), relay: relay, direction: "user")
        }
      case .withdrawAuthPrompt(let prompt):
        records.openPrompts.remove(prompt)
      case .signAuth(let request):
        let template = request.template
        if let signer {
          let event = signer.sign(
            createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
          enqueue(.input(.authSigned(request.attempt, event)), relay: relay, direction: "signer")
        } else {
          enqueue(.input(.authSigningFailed(request.attempt, "no signer")), relay: relay, direction: "signer")
        }
      case .routeCannotServe(_, let reason):
        records.cannotServe.append(relay)
        if sync != nil { deferred.append(.sync(.routeCannotServe(relay, reason: reason))) }
      case .authenticated: records.authenticated.append(relay)
      default: break
      }
    }

    private mutating func send(_ message: ClientMessage, relay: RelayURL) {
      guard let bytes = try? message.encoded() else {
        records.violations.append("could not encode \(message.type) for \(relay)")
        return
      }
      log(relay, "> " + (String(validating: bytes, as: UTF8.self) ?? "<invalid UTF-8>"))
      if case .req(let id, _) = message {
        let owner = sessions[relay]?.requests.owner(ofSubscription: id)
        let key = "\(relay.string) \(id)"
        if let owner { records.subscriptionOwners[key, default: []].append(owner.request) }
        if let mode = owner?.mode {
          if let known = records.subscriptionModes[key], known != mode {
            records.violations.append("subscription \(key) used for \(known) and \(mode)")
          }
          records.subscriptionModes[key] = mode
        }
      }
      enqueue(.toRelay(message), relay: relay, direction: "out")
    }

    private mutating func received(_ event: Event, for id: RequestID, relay: RelayURL) {
      records.requestTrail[id, default: []].append("event \(event.id.hex.prefix(8))")
      guard let verified = VerifiedEvent(verifying: event) else {
        records.violations.append("unverifiable event \(event.id) from \(relay)")
        if Self.isSync(id) { deferred.append(.sync(.events(relay, id, [event], unstored: [event.id]))) }
        return
      }
      if Self.isSync(id) {
        // A store write that fails is what the sync machine must see: no coverage over that event.
        let result = try? store.insert([verified], from: relay)
        let stored = result != nil
        if !stored { syncRecords.unstored.append(event.id) }
        if DailyLook.isRequest(id), result?.inserted.contains(event.id) == true,
          DailyLook.postKinds.contains(event.kind)
        {
          syncRecords.finds.append(
            LearnedRelays.Find(id: event.id, author: event.pubkey, createdAt: event.createdAt, relay: relay))
        }
        deferred.append(.sync(.events(relay, id, [event], unstored: stored ? [] : [event.id])))
        return
      }
      storing { _ = try $0.insert([verified], from: relay) }
      if Self.isDiscovery(id) { deferred.append(.discovery(.events(id, [event]))) }
      if pagerOfRequest[id] != nil { pageEvents[id, default: []].append(event) }
    }

    private mutating func finished(_ id: RequestID, _ outcome: RequestOutcome, relay: RelayURL) {
      records.requestTrail[id, default: []].append("finished")
      records.outcomes[id] = outcome
      if case .compared(let held, _)? = outcome.ends.first { storing { try $0.noteSeen(held, on: relay) } }
      if Self.isSync(id) { deferred.append(.sync(.finished(relay, id, outcome))) }
      if Self.isDiscovery(id) { deferred.append(.discovery(.finished(id))) }
      if NoteLookups.isLookup(id) { deferred.append(.noteFinished(id, answered: outcome.allEOSE)) }
      guard let index = pagerOfRequest.removeValue(forKey: id) else { return }
      let events = pageEvents.removeValue(forKey: id) ?? []
      deferred.append(.page(index, events, outcome))
    }

    mutating func runPager(_ index: Int, _ commands: [RangePager.Command]) {
      let relay = pagers[index].relay
      pageCaps.disprove(relay: relay, returned: pagers[index].largestPage)
      defer {
        // A pager's proof counts once, when it stops.
        if pagers[index].status != .paging, pagers[index].status != .idle, provedRecorded.insert(index).inserted,
          let cap = pagers[index].provenCap
        {
          pageCaps.record(cap, relay: relay, at: clock.now)
        }
      }
      for command in commands {
        switch command {
        case .fetch(let piece, let filter):
          let id = nextRequestID("page\(index).\(piece)")
          pagerOfRequest[id] = PagerPiece(pager: index, piece: piece)
          submit(RequestSpec(id: id, mode: .fetch, filters: [filter]), to: relay)
        case .completed(let interval):
          storing { try $0.recordCompleted(interval, account: World.account) }
          records.completed.append(interval)
        case .stalled(let reason):
          records.stalls[relay, default: []].append(reason)
        }
      }
    }

    /// Work that must wait until the commands of the current input are all carried out (so a pager's next REQ never
    /// goes out before the CLOSE that freed its slot).
    enum Deferred: Hashable, Sendable {
      case page(PagerPiece, [Event], RequestOutcome)
      case authPending(Int)
      case sync(SyncInput)
      case outbox(OutboxMachine.Input)
      case discovery(DiscoveryMachine.Input)
      case noteWave(Int)
      case noteFinished(RequestID, answered: Bool)
      case noteExpired(Int)
    }

    /// Work that ends in the moment it is asked for asks for more, and so on through all relays: the rest of such a
    /// chain is left to the outer loop, or the stack of a test would not hold it.
    mutating func runDeferred() {
      guard deferredDepth < 4 else { return }
      deferredDepth += 1
      defer { deferredDepth -= 1 }
      while !deferred.isEmpty { run(deferred.removeFirst()) }
    }

    private mutating func run(_ next: Deferred) {
      switch next {
      case .page(let target, let events, let outcome):
        let relay = pagers[target.pager].relay
        if let limits = sessions[relay]?.requests.limits {
          runPager(target.pager, pagers[target.pager].handle(.limits(limits)))
        }
        runPager(target.pager, pagers[target.pager].handle(.page(piece: target.piece, events, outcome)))
      case .authPending(let index):
        runPager(index, pagers[index].handle(.authPending))
      case .sync(let input): runSync(input)
      case .outbox(let input): runOutbox(input)
      case .discovery(let input): runDiscovery(input)
      case .noteWave(let lookup): advanceNotes(lookup)
      case .noteFinished(let id, let answered): noteRequestFinished(id, answered: answered)
      case .noteExpired(let lookup): noteLookupExpired(lookup)
      }
    }

    // MARK: - Delivery

    mutating func deliver(_ item: Queued) {
      let relay = item.relay
      if item.generation != generation[relay, default: 0], item.message.belongsToConnection { return }
      switch item.message {
      case .toRelay(let message): relayReceives(message, relay: relay)
      case .toClient(let message):
        let bytes = message.encoded()
        guard let decoded = try? RelayMessage(json: bytes) else {
          records.violations.append("could not decode a relay message from \(relay)")
          return
        }
        log(relay, "< " + (String(validating: bytes, as: UTF8.self) ?? "<invalid UTF-8>"))
        if ["EVENT", "EOSE", "OK"].contains(decoded.type) { answeredSinceOpen.insert(relay) }
        input(.received(decoded), to: relay)
      case .opened:
        transportOpen.insert(relay)
        attemptEnded(relay, reached: true)
        openedAt[relay] = clock.now
        answeredSinceOpen.remove(relay)
        log(relay, "opened")
        let greeting = fakes[relay]?.connect() ?? []
        input(.opened, to: relay)
        for message in greeting { enqueue(.toClient(message), relay: relay, direction: "in") }
      case .closed(let end): closed(end, by: relay)
      case .pong: pong(relay)
      case .input(let sessionInput): input(sessionInput, to: relay)
      }
    }

    /// The shell passes the home sessions' pongs to the sync machine: the connection was open now.
    private mutating func pong(_ relay: RelayURL) {
      input(.pong, to: relay)
      if sync != nil { deferred.append(.sync(.heard(relay))) }
    }

    private mutating func relayReceives(_ message: ClientMessage, relay: RelayURL) {
      guard transportOpen.contains(relay), let bytes = try? message.encoded(),
        let decoded = try? ClientMessage(json: bytes), var fake = fakes[relay]
      else { return }
      let output = fake.receive(decoded, at: clock.now.milliseconds)
      fakes[relay] = fake
      for answer in output.messages {
        var delay = Interval.zero
        if case .ok = answer { delay = setups[relay]?.publishDelay ?? .zero }
        enqueue(.toClient(answer), relay: relay, direction: "in", after: delay)
      }
      if let code = output.closeCode {
        transportOpen.remove(relay)
        log(relay, "relay drops \(code)")
        enqueue(.closed(ConnectionEnd(code: code)), relay: relay, direction: "in")
      }
    }

    // MARK: - Checks

    /// A backoff reset must come from a healthy connection: open at least 30 s and answered EVENT, EOSE or OK. One the
    /// relay closed is open for the session until it hears of it.
    private mutating func checkHealthy(_ relay: RelayURL) {
      let isClosing = queue.contains { item in
        guard item.relay == relay, case .closed = item.message else { return false }
        return item.generation == generation[relay, default: 0]
      }
      guard let opened = openedAt[relay], isClosing || transportOpen.contains(relay) else {
        records.violations.append("healthy without an open connection on \(relay) at \(clock.now)")
        return
      }
      if clock.now - opened < .seconds(30) {
        records.violations.append("healthy after \(clock.now - opened) open on \(relay)")
      }
      if !answeredSinceOpen.contains(relay) {
        records.violations.append("healthy without an answer on \(relay) at \(clock.now)")
      }
    }

    mutating func checkBackoff(
      _ relay: RelayURL, before: Int, after: Int, input: SessionInput, commands: [SessionCommand]
    ) {
      guard after < before, input != .resetBackoff else { return }
      if !commands.contains(.health(.healthy)) {
        records.violations.append("backoff reset without a healthy connection on \(relay) at \(clock.now)")
      }
    }

    /// A store write; a failure is a violation of the run.
    mutating func storing(_ write: (inout any SyncStore) throws -> Void) {
      do {
        try write(&store)
      } catch {
        records.violations.append("store write failed: \(error)")
      }
    }

    mutating func log(_ relay: RelayURL, _ text: String) {
      records.log.append("t=\(clock.now.milliseconds) \(relay.string) \(text)")
    }
  }

  extension WorldMessage {
    /// Messages that die with their connection (everything but inputs from the user or the signer).
    var belongsToConnection: Bool {
      if case .input = self { return false }
      return true
    }
  }

  /// One piece of one range pager: the target of a page request.
  struct PagerPiece: Hashable, Sendable {
    let pager: Int
    let piece: Int
  }
#endif
