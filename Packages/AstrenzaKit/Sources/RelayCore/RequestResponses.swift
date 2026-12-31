import AstrenzaCore
import NostrKit

// Relay messages, processed one at a time in wire order: an EOSE is handled only after every EVENT before it.
extension RequestMachine {
  mutating func received(_ message: RelayMessage, now: Instant, _ commands: inout [RequestCommand]) {
    switch message {
    case .event(let id, let event): receivedEvent(id, event, now: now, &commands)
    case .eose(let id, let hints): receivedEOSE(id, hints: hints, now: now, &commands)
    case .closed(let id, let reason): receivedClosed(id, reason: reason, now: now, &commands)
    case .count(let id, let result):
      guard let subscription = subscriptions[id], subscription.phase == .active, subscription.operation == .count
      else { return }
      commands.append(.cancel(.eoseIdle(subscriptionID: id)))
      end(id, .counted(result), &commands)
    case .ok(let eventID, let accepted, let reason):
      receivedOK(eventID, accepted: accepted, reason: reason, now: now, &commands)
    case .notice(let text): receivedNotice(text, now: now, &commands)
    case .negMsg(let id, let message): receivedComparison(id, message, now: now, &commands)
    case .negErr(let id, let reason): comparisonRefused(id, reason, now: now, &commands)
    case .auth: break  // It goes to the AUTH machine.
    }
  }

  private mutating func receivedEvent(_ id: String, _ event: Event, now: Instant, _ commands: inout [RequestCommand]) {
    // Events for a subscription we already closed are normal and dropped.
    guard let subscription = subscriptions[id], subscription.phase == .active else { return }
    guard subscription.filters.contains(where: { $0.admits(event) }) else {
      commands.append(.diagnostic(.eventOutsideFilter(subscriptionID: id, event.id)))
      return
    }
    if subscription.comparison != nil, subscriptions[id]?.comparison?.takes(event.id) != true { return }
    if let limit = subscription.searchLimit, !subscription.eoseReceived {
      // Past its limit nothing counts, not as progress either.
      guard subscription.taken < limit else { return }
      subscriptions[id]?.taken += 1
    }
    subscriptions[id]?.answered = true
    if !subscription.eoseReceived, !subscription.idleTimedOut {
      // Relay progress restarts the idle timeout.
      commands.append(.schedule(.eoseIdle(subscriptionID: id), at: now + config.eoseIdleTimeout))
    }
    commands.append(.event(subscription.request, event))
  }

  private mutating func receivedEOSE(
    _ id: String, hints: [EOSEHint]?, now: Instant, _ commands: inout [RequestCommand]
  ) {
    guard let subscription = subscriptions[id], subscription.phase == .active, !subscription.eoseReceived else {
      return
    }
    guard subscription.operation != .compare else { return batchEnded(id, now: now, &commands) }
    subscriptions[id]?.answered = true
    subscriptions[id]?.eoseReceived = true
    subscriptions[id]?.eoseHints = hints ?? []
    // The relay served it. Earlier concurrency refusals stop counting only once the stream stays open a while (L5).
    subscriptions[id]?.servedAt = now
    commands.append(.cancel(.eoseIdle(subscriptionID: id)))
    resetRateLevel(subscription.operation.rawValue, &commands)
    shapesServed(subscription, &commands)
    if subscription.mode == .stream {
      commands.append(.caughtUp(subscription.request, .eose(hints: hints)))
      if let hints = servedHints(subscription.request) { commands.append(.streamServed(subscription.request, hints)) }
    } else {
      commands.append(.send(.close(subscriptionID: id)))
      end(id, subscription.isUnproven ? Self.unproven : .eose(hints: hints), &commands)
    }
  }

  /// When every chunk of the stream is open and answered with EOSE since it was last sent: the hints of those EOSEs, in
  /// chunk order, each once. Nil while one is not.
  private func servedHints(_ request: RequestID) -> [EOSEHint]? {
    guard let chunks = requests[request]?.chunks, !chunks.isEmpty,
      chunks.allSatisfy({ subscriptions[$0]?.phase == .active && subscriptions[$0]?.eoseReceived == true })
    else { return nil }
    var hints: [EOSEHint] = []
    for hint in chunks.flatMap({ subscriptions[$0]?.eoseHints ?? [] }) where !hints.contains(hint) {
      hints.append(hint)
    }
    return hints
  }

  private mutating func receivedClosed(
    _ id: String, reason: RelayReason, now: Instant, _ commands: inout [RequestCommand]
  ) {
    guard let subscription = subscriptions[id], subscription.phase == .active else { return }
    guard subscription.operation != .compare else { return comparisonRefused(id, reason, now: now, &commands) }
    let activeBefore = activeCount
    if subscription.mode == .stream { commands.append(.streamInterrupted(subscription.request, reason)) }
    if !subscription.eoseReceived { commands.append(.cancel(.eoseIdle(subscriptionID: id))) }
    // The relay closed it: the slot is free from here on.
    subscriptions[id]?.phase = .queued(notBefore: nil)
    subscriptions[id]?.eoseReceived = false
    subscriptions[id]?.idleTimedOut = false
    subscriptions[id]?.servedAt = nil
    if let servedAt = subscription.servedAt, now - servedAt >= config.concurrencyRefusalsForgivenAfter {
      // Served and left open for a while: refusals before that were another episode.
      subscriptions[id]?.concurrencyRefusals = 0
    }
    switch reason.prefix {
    case .authRequired:
      if subscription.authReplayed {
        // Replayed once already: no second replay.
        commands.append(.diagnostic(.closed(subscriptionID: id, reason)))
        end(id, .closed(reason), &commands)
      } else {
        // A search alone does not say so: when the AUTH fails, only the search ends, and the relay goes on being read.
        if !subscription.isSearch { readsNeedAuth = true }
        subscriptions[id]?.phase = .awaitingAuth
        commands.append(.closedAndRetried(subscription.request, reason))
        commands.append(.authRequired)
      }
    case .rateLimited:
      let delay = rateDelay(subscription.operation.rawValue, reason: reason, now: now, &commands)
      subscriptions[id]?.phase = .queued(notBefore: now + delay)
      let given = reason.retryAfterMilliseconds.map { Interval.milliseconds(Int64($0)) }
      commands.append(.rateLimited(subscription.request, RateLimit(relayDelay: given, wait: delay)))
    default: closedOtherwise(subscription, reason: reason, activeBefore: activeBefore, now: now, &commands)
    }
  }

  /// A CLOSED that is not AUTH or rate: a concurrency refusal sends the chunk again (until it has been refused too
  /// often), any other ends it. A search the relay had served is not refused, whatever it says: it gave what it has and
  /// sends no new posts by itself, for now or at all. Whoever asked decides when to ask again.
  private mutating func closedOtherwise(
    _ subscription: Subscription, reason: RelayReason, activeBefore: Int, now: Instant,
    _ commands: inout [RequestCommand]
  ) {
    let id = subscription.id
    let wasServed = subscription.isSearch && subscription.eoseReceived
    guard !wasServed, RefusalText.isTooManySubscriptions(reason.raw) else {
      commands.append(.diagnostic(.closed(subscriptionID: id, reason)))
      learnRefusal(of: subscription, reason: reason, now: now, &commands)
      end(id, .closed(reason), &commands)
      return
    }
    concurrencyRefused(id, activeBefore: activeBefore, endAs: .closed(reason), now: now, &commands)
    if subscriptions[id] != nil { commands.append(.closedAndRetried(subscription.request, reason)) }
  }

  private mutating func receivedOK(
    _ eventID: EventID, accepted: Bool, reason: RelayReason, now: Instant, _ commands: inout [RequestCommand]
  ) {
    guard let publish = publishes[eventID], publish.phase == .active else { return }
    commands.append(.cancel(.publishAnswer))
    if accepted {
      publishes[eventID] = nil
      resetRateLevel("EVENT", &commands)
      commands.append(.published(eventID, accepted: true, reason: reason))
      return
    }
    switch reason.prefix {
    case .authRequired where !publish.authReplayed:
      publishes[eventID]?.phase = .awaitingAuth
      commands.append(.authRequired)
    case .rateLimited where publish.limits + 1 < config.limitedPublishAttempts:
      let delay = rateDelay("EVENT", reason: reason, now: now, &commands)
      publishes[eventID]?.phase = .queued(notBefore: now + delay)
      publishes[eventID]?.limits += 1
    default:
      commands.append(.diagnostic(.publishRejected(eventID, reason)))
      endPublish(eventID, reason, &commands)
    }
  }

  /// Every NOTICE is surfaced. One that says we have too many subscriptions lowers the cap; one that names an
  /// unanswered request we sent (by subscription id, or an unknown or unsupported message type while a COUNT or
  /// NEG request waits) ends that request as refused instead of waiting for its timeout.
  private mutating func receivedNotice(_ text: String, now: Instant, _ commands: inout [RequestCommand]) {
    commands.append(.diagnostic(.notice(text)))
    let waiting = subscriptions.values.filter { $0.phase == .active && !$0.answered }.sorted {
      $0.sequence > $1.sequence
    }
    if RefusalText.isTooManySubscriptions(text), let newest = waiting.first {
      let activeBefore = activeCount
      if newest.mode == .stream { commands.append(.streamInterrupted(newest.request, RelayReason(text))) }
      closeIfActive(newest.id, &commands)
      subscriptions[newest.id]?.phase = .queued(notBefore: nil)
      concurrencyRefused(newest.id, activeBefore: activeBefore, endAs: .refused(text), now: now, &commands)
      return
    }
    let tokens = RefusalText.tokens(text)
    var named = subscriptions.values.filter { $0.phase == .active && tokens.contains($0.id) }.sorted {
      $0.sequence < $1.sequence
    }
    if named.isEmpty, RefusalText.isUnknownMessage(text) {
      let mentions = text.lowercased()
      let candidates = waiting.filter { $0.operation != .req }
      let preferred = candidates.first { mentions.contains($0.operation == .count ? "count" : "neg") }
      if let target = preferred ?? candidates.first { named = [target] }
    }
    for subscription in named {
      if subscription.mode == .stream { commands.append(.streamInterrupted(subscription.request, RelayReason(text))) }
      closeIfActive(subscription.id, &commands)
      commands.append(.diagnostic(.requestRefusedByNotice(subscription.request, text)))
      end(subscription.id, .refused(text), &commands)
    }
  }
}

/// Reading relay refusal texts. Relays word these freely, so the checks look for the usual phrasings.
enum RefusalText {
  /// Only adjacent subscription or concurrent-REQ wording: "too many filters (in subscription)", "too many requests"
  /// (a rate) and a bare "REQ" are other refusals.
  static func isTooManySubscriptions(_ text: String) -> Bool {
    let text = text.lowercased()
    let phrases = ["too many concurrent", "max_subscriptions", "maximum subscriptions", "subscription limit"]
    if phrases.contains(where: text.contains) { return true }
    // "too many subscriptions", also with words from a small set between ("too many open subscriptions", "too many
    // active reqs"). Any other word in between makes it another refusal: "too many filters in subscriptions" is about
    // filters (M2b-3 review m3).
    let between: Set<String> = ["open", "active", "concurrent"]
    let words = text.split { !$0.isLetter && $0 != "_" }.map(String.init)
    for index in words.indices.dropLast() where words[index] == "too" && words[index + 1] == "many" {
      let rest = words[(index + 2)...].drop { between.contains($0) }
      if let noun = rest.first, noun == "subscriptions" || noun == "reqs" { return true }
    }
    return false
  }

  static func isUnknownMessage(_ text: String) -> Bool {
    let text = text.lowercased()
    return ["unknown", "unsupported", "not supported", "not implemented", "invalid message", "bad msg"].contains {
      text.contains($0)
    }
  }

  static func relayClass(_ text: String) -> RelayClass? {
    let text = text.lowercased()
    let searchOnly = [
      "search-only", "search only", "only search", "only nip-50", "search queries only", "requires search",
    ]
    if searchOnly.contains(where: text.contains) { return .searchOnly }
    if text.contains("write-only") || text.contains("write only") || text.contains("writeonly")
      || text.contains("does not serve reads") || text.contains("reads are not")
    {
      return .writeOnly
    }
    return nil
  }

  /// Words of a text, splitting on characters that never occur in our subscription ids (`:` included, so
  /// "on rc-f1: bad filter" names rc-f1).
  static func tokens(_ text: String) -> Set<String> {
    let separators = text.unicodeScalars.map { scalar -> Character in
      let allowed =
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
        || scalar == "_"
      return allowed ? Character(scalar) : " "
    }
    return Set(String(separators).split(separator: " ").map(String.init))
  }
}
