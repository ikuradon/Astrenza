import AstrenzaCore

// The transitions of `ConnectionMachine`, one function per input.
extension ConnectionMachine {

  mutating func setDemand(_ value: Bool, now: Instant, _ commands: inout [ConnectionCommand]) {
    demand = value
    guard policy == .lazy else { return }
    if value {
      graceRunning = false
      cancel(.idleGrace, &commands)
      connectIfWanted(now: now, &commands)
      return
    }
    switch phase {
    case .open, .connecting:
      graceRunning = true
      schedule(.idleGrace, at: now + config.idleGrace, &commands)
    default:
      // A pending reconnect stays scheduled: new demand during the backoff waits for it, and when it fires with no
      // demand the relay stays idle.
      break
    }
  }

  mutating func opened(now: Instant, _ commands: inout [ConnectionCommand]) {
    guard phase == .connecting else { return }
    phase = .open(since: now)
    answered = false
    healthyReached = false
    probing = false
    schedule(.healthy, at: now + config.healthyAfter, &commands)
    schedule(.ping, at: now + config.pingInterval, &commands)
    commands.append(.up)
  }

  mutating func relayAnswered(now: Instant, _ commands: inout [ConnectionCommand]) {
    probeAnswered(&commands)
    guard case .open(let since) = phase else { return }
    answered = true
    if now - since >= config.healthyAfter { markHealthy(&commands) }
  }

  mutating func probeAnswered(_ commands: inout [ConnectionCommand]) {
    guard probing else { return }
    probing = false
    cancel(.probeTimeout, &commands)
  }

  /// There is no connection, or there may be one again.
  mutating func noConnection(_ input: ConnectionInput, now: Instant, _ commands: inout [ConnectionCommand]) {
    switch input {
    case .closed(let end, let refusedUntil): transportClosed(end, refusedUntil: refusedUntil, now: now, &commands)
    case .heldBack(let hold): heldBack(hold, &commands)
    default: letThrough(now: now, &commands)
    }
  }

  private mutating func transportClosed(
    _ end: ConnectionEnd, refusedUntil: Instant?, now: Instant, _ commands: inout [ConnectionCommand]
  ) {
    switch phase {
    case .open, .connecting: break
    default: return  // We closed it ourselves, or it is already handled.
    }
    if end.code == Self.doNotReconnectCode {
      let wasOpen = isOpen
      cancelAll(&commands)
      phase = .closedForGood
      if wasOpen { commands.append(.down) }
      commands.append(.closedForGood)
      return
    }
    if let refusedUntil { return refused(until: refusedUntil, &commands) }
    connectionFailed(now: now, &commands)
    if end.isBusy, case .waiting(let until) = phase { hold = ConnectionHold(until: until, reason: .busy) }
  }

  /// No failure: the relay is there, and says itself when it takes the next connection.
  mutating func refused(until: Instant, _ commands: inout [ConnectionCommand]) {
    let wasOpen = isOpen
    cancelAll(&commands)
    commands.append(wasOpen ? .down : .attemptFailed)
    hold = ConnectionHold(until: until, reason: .refused)
    guard foreground, pathAvailable else {
      phase = foreground ? .offline : .background
      return
    }
    wait(until: until, &commands)
  }

  /// The attempt never began. What asks for it waits as in any backoff, and nothing counts as failed.
  mutating func heldBack(_ hold: ConnectionHold, _ commands: inout [ConnectionCommand]) {
    guard phase == .connecting else { return }
    self.hold = hold
    wait(until: hold.until, &commands)
  }

  mutating func letThrough(now: Instant, _ commands: inout [ConnectionCommand]) {
    guard hold?.reason == .floor else { return }
    hold = nil
    guard case .waiting = phase else { return }
    cancel(.reconnect, &commands)
    phase = .idle
    connectIfWanted(now: now, &commands)
  }

  /// The connection attempt failed or an open connection dropped (closed by the relay or found dead).
  mutating func connectionFailed(now: Instant, _ commands: inout [ConnectionCommand]) {
    let wasOpen = isOpen
    let wasConnecting = phase == .connecting
    cancelAll(&commands)
    if wasOpen { commands.append(.down) }
    if wasConnecting { commands.append(.attemptFailed) }
    if !failingReported {
      failingReported = true
      commands.append(.failing(true))
    }
    let step = failures
    failures += 1
    if failures >= config.suppressAfterFailures, !isSuppressed(at: now) {
      suppressionLevel += 1
      let duration = min(config.suppressionCap, config.suppressionBase * (Int64(1) << min(suppressionLevel - 1, 20)))
      suppressedUntil = now + duration
      commands.append(.suppressed(until: now + duration))
    }
    guard foreground, pathAvailable else {
      phase = foreground ? .offline : .background
      return
    }
    // The backoff runs even when nothing wants the connection now (a lazy relay whose requests were cancelled while it
    // was connecting): new demand waits for it, and when it ends with no demand the relay stays idle. Otherwise every
    // submit-cancel-fail cycle would open at once.
    wait(until: now + backoffDelay(step: step), &commands)
  }

  mutating func wait(until: Instant, _ commands: inout [ConnectionCommand]) {
    phase = .waiting(until: until)
    schedule(.reconnect, at: until, &commands)
  }

  /// `backoffBase * 2^step`, capped, with ±`jitterPercent` jitter from the seeded generator.
  public mutating func backoffDelay(step: Int) -> Interval {
    let shift = Int64(1) << Int64(min(step, 30))
    let base = min(config.backoffCap.milliseconds, config.backoffBase.milliseconds &* shift)
    let spread = base * config.jitterPercent / 100
    return .milliseconds(base + random.int64(in: -spread...spread))
  }

  mutating func markHealthy(_ commands: inout [ConnectionCommand]) {
    guard !healthyReached else { return }
    healthyReached = true
    failures = 0
    suppressionLevel = 0
    if suppressedUntil != nil {
      suppressedUntil = nil
      commands.append(.unsuppressed)
    }
    if failingReported {
      failingReported = false
      commands.append(.failing(false))
    }
    commands.append(.healthy)
  }

  mutating func fired(_ timer: ConnectionTimer, now: Instant, _ commands: inout [ConnectionCommand]) {
    guard scheduled.remove(timer) != nil else { return }  // Cancelled or stale.
    switch timer {
    case .reconnect:
      guard case .waiting = phase else { return }
      phase = .idle
      hold = nil
      connectIfWanted(now: now, &commands)
    case .healthy:
      if answered { markHealthy(&commands) }
    case .idleGrace: idleGraceEnded(&commands)
    case .ping:
      guard isOpen else { return }
      commands.append(.sendPing)
      schedule(.pingTimeout, at: now + config.pingTimeout, &commands)
    case .pingTimeout, .probeTimeout:
      guard isOpen else { return }
      // The socket is dead: close it and go through the failure path without waiting for the transport.
      commands.append(.close(code: Self.normalCloseCode))
      connectionFailed(now: now, &commands)
    }
  }

  /// A sign of life from the relay: an answer to a request, a pong, or the probe's answer.
  mutating func heard(_ input: ConnectionInput, now: Instant, _ commands: inout [ConnectionCommand]) {
    switch input {
    case .answered: relayAnswered(now: now, &commands)
    case .pong: pong(now: now, &commands)
    default: probeAnswered(&commands)
    }
  }

  mutating func pong(now: Instant, _ commands: inout [ConnectionCommand]) {
    cancel(.pingTimeout, &commands)
    probeAnswered(&commands)
    if isOpen { schedule(.ping, at: now + config.pingInterval, &commands) }
  }

  mutating func idleGraceEnded(_ commands: inout [ConnectionCommand]) {
    graceRunning = false
    guard policy == .lazy, !demand else { return }
    let wasOpen = isOpen
    switch phase {
    case .open, .connecting:
      cancelAll(&commands)
      phase = .idle
      commands.append(.close(code: Self.normalCloseCode))
      if wasOpen { commands.append(.down) }
    default: break
    }
  }

  mutating func goBackground(_ commands: inout [ConnectionCommand]) {
    foreground = false
    let wasOpen = isOpen
    switch phase {
    case .open, .connecting:
      cancelAll(&commands)
      commands.append(.close(code: Self.normalCloseCode))
      if wasOpen { commands.append(.down) }
      phase = .background
    case .waiting, .idle, .offline:
      cancelAll(&commands)
      phase = .background
    case .background, .closedForGood: break
    }
  }

  mutating func goForeground(now: Instant, _ commands: inout [ConnectionCommand]) {
    foreground = true
    switch phase {
    case .background:
      phase = pathAvailable ? .idle : .offline
      connectIfWanted(now: now, &commands)
    case .idle:
      connectIfWanted(now: now, &commands)
    case .open:
      // The shell did not close the socket before suspension: check that it still works.
      startProbe(now: now, &commands)
    default: break
    }
  }

  mutating func networkPath(available: Bool, now: Instant, _ commands: inout [ConnectionCommand]) {
    pathAvailable = available
    guard foreground else { return }
    if !available {
      let wasOpen = isOpen
      switch phase {
      case .open, .connecting, .waiting, .idle:
        cancelAll(&commands)
        if phase == .connecting || wasOpen { commands.append(.close(code: Self.normalCloseCode)) }
        if wasOpen { commands.append(.down) }
        phase = .offline
      default: break
      }
      return
    }
    switch phase {
    case .offline:
      phase = .idle
      connectIfWanted(now: now, &commands)
    case .waiting:
      // A path change means an immediate retry.
      cancel(.reconnect, &commands)
      phase = .idle
      connectIfWanted(now: now, &commands)
    case .open:
      startProbe(now: now, &commands)
    default: break
    }
  }

  mutating func resetBackoff(now: Instant, _ commands: inout [ConnectionCommand]) {
    failures = 0
    suppressionLevel = 0
    if suppressedUntil != nil {
      suppressedUntil = nil
      commands.append(.unsuppressed)
    }
    if failingReported {
      failingReported = false
      commands.append(.failing(false))
    }
    if case .waiting = phase {
      cancel(.reconnect, &commands)
      phase = .idle
      connectIfWanted(now: now, &commands)
    }
  }

  // MARK: - Helpers

  mutating func startProbe(now: Instant, _ commands: inout [ConnectionCommand]) {
    guard !probing else { return }
    probing = true
    commands.append(.sendProbe)
    schedule(.probeTimeout, at: now + config.probeTimeout, &commands)
  }

  mutating func connectIfWanted(now: Instant, _ commands: inout [ConnectionCommand]) {
    guard phase == .idle, wanted, foreground, pathAvailable else { return }
    if let hold, now < hold.until { return wait(until: hold.until, &commands) }
    hold = nil
    phase = .connecting
    commands.append(.open)
  }

  mutating func schedule(_ timer: ConnectionTimer, at deadline: Instant, _ commands: inout [ConnectionCommand]) {
    scheduled.insert(timer)
    commands.append(.schedule(timer, at: deadline))
  }

  mutating func cancel(_ timer: ConnectionTimer, _ commands: inout [ConnectionCommand]) {
    guard scheduled.remove(timer) != nil else { return }
    commands.append(.cancel(timer))
  }

  mutating func cancelAll(_ commands: inout [ConnectionCommand]) {
    for timer in ConnectionTimer.allCases { cancel(timer, &commands) }
    graceRunning = false
    probing = false
  }
}
