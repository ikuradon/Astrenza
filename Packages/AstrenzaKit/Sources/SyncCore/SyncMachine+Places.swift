import AstrenzaCore
import RelayCore

// The few places of a return (`Budget.resume`): a relay has one while its newest pages load.
extension SyncMachine {
  /// The relays of the plan in the order in which they are asked.
  var resumeOrder: [RelayURL] { OutboxPlanner.burstOrder(plan, own: Set(ownReadRelays)) }

  /// Queues relays for a resume and starts as many as the resume budget allows.
  mutating func queueResume(_ relays: [RelayURL], _ output: inout [SyncCommand]) {
    for relay in relays where !resumeQueue.contains(relay) {
      if comesLate(relay) {
        if reach.late.isEmpty {
          output.append(.scheduleTimer(.steady, at: reach.heldSince + config.steadyAfter))
        }
        if !reach.late.contains(relay) { reach.late.append(relay) }
      } else {
        reach.late.removeAll { $0 == relay }
        resumeQueue.append(relay)
      }
    }
    pumpResume(&output)
  }

  // MARK: - Relays for a few people

  /// There is a network for a while already, and the app is in front.
  var isSteady: Bool { now >= reach.heldSince + config.steadyAfter }

  /// Not one of the account's own, and not where everybody follows few people: each relay is read for one or two then.
  private func comesLate(_ relay: RelayURL) -> Bool {
    !isSteady && plan.relays.count > config.readAtOnce && !isConnected(relay) && !ownReadRelays.contains(relay)
      && (relays[relay]?.authors.count ?? 0) <= config.fewPeople
  }

  mutating func networkIsSteady(_ output: inout [SyncCommand]) {
    let waiting = reach.late
    reach.late = []
    queueResume(waiting, &output)
  }

  mutating func dropLate(_ output: inout [SyncCommand]) {
    guard !reach.late.isEmpty else { return }
    reach.late = []
    output.append(.cancelTimer(.steady))
  }

  /// The gaps of the home timeline to show. What a relay has to send that waits for a steady network or is being asked
  /// for its newest pages is not missing yet: a row would come at every return and leave again some seconds later.
  public func shownGaps(unixNow: Int64) -> GapReport {
    var report = homeGaps(unixNow: unixNow)
    var asked: [RelayURL: Int64] = [:]
    for relay in reach.late { asked[relay] = unixNow }
    for relay in pathAvailable && foreground ? resumingRelays : [] {
      // Its new stream counts from when it was sent, so what its pages still have to bring ends a second before.
      let isPaged = !resumeQueue.contains(relay)
      asked[relay] = isPaged ? relays[relay]?.pagedUntil.map { $0 - 1 } ?? unixNow : unixNow
    }
    for (relay, until) in asked {
      for author in relays[relay]?.authors ?? [] {
        guard var missing = report.missing[author] else { continue }
        missing.removeAll { $0.upperBound >= until }
        report.missing[author] = missing.isEmpty ? nil : missing
      }
    }
    return report
  }

  // MARK: - Another machine beside this one

  /// The relays Home reads changed: the timeline in its place gives up what is above the number for both.
  mutating func othersRead(_ relays: Set<RelayURL>, _ output: inout [SyncCommand]) {
    guard relays != reservedSockets else { return }
    reservedSockets = relays
    guard account != nil, relays.union(plan.relays).count > config.budget.socketCap else { return }
    apply(replan(), &output)
  }

  /// Starts queued resumes while places are free. The connected ones go first, and wait only for one another: on a slow
  /// network the places of those that still connect are given up a moment later (`gaveUpWaiting`), and until then the
  /// relays that could load would wait for relays that cannot.
  mutating func pumpResume(_ output: inout [SyncCommand]) {
    while canPage, !resumeQueue.isEmpty {
      let resuming = Set(ranges.values.filter { $0.purpose == .resume }.map(\.relay))
      let places = max(1, config.budget.resume)
      let connected = resumeQueue.firstIndex { isConnected($0) }
      let taken = connected == nil ? resuming.count : resuming.count { isConnected($0) }
      guard taken < places else { return }
      startResume(resumeQueue.remove(at: connected ?? 0), &output)
    }
  }

  /// The relay did not open in time and gives its place to the next one: a few that hang would hold up all the others
  /// for as long as a resume may take. It resumes when it opens (`reconnected`).
  mutating func gaveUpWaiting(for relay: RelayURL, _ output: inout [SyncCommand]) {
    guard !isConnected(relay) else { return }
    for id in ranges.keys.sorted() where ranges[id]?.relay == relay && ranges[id]?.purpose == .resume {
      end(id, .stalled(.unreachable), &output)
    }
  }

  private func isConnected(_ relay: RelayURL) -> Bool { statuses[relay]?.link == .open }
}
