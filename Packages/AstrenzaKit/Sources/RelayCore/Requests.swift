import AstrenzaCore
import NostrCrypto
import NostrKit

/// Live (`stream`) requests stay open after EOSE; one-shot (`fetch`) requests are closed at EOSE. They never share a
/// REQ (decision 0002, "Transport").
public enum RequestMode: String, Hashable, Sendable {
  case stream
  case fetch
}

/// A request a caller submits to one relay.
public struct RequestSpec: Hashable, Sendable {
  public var id: RequestID
  public var mode: RequestMode
  public var operation: RequestOperation
  public var filters: [Filter]
  /// Split home filters into kind classes (`RequestPlanner.homeKindClasses`).
  public var splitKindClasses: Bool
  /// The stored events the filter matches, for a comparison. The shell adds them where it submits the request.
  public var known: [Negentropy.Item] = []

  public init(
    id: RequestID, mode: RequestMode, operation: RequestOperation = .req, filters: [Filter],
    splitKindClasses: Bool = false
  ) {
    self.id = id
    self.mode = mode
    self.operation = operation
    self.filters = filters
    self.splitKindClasses = splitKindClasses
  }

  /// What the ids of its subscriptions have behind the prefix.
  var letter: String {
    switch operation {
    case .count: "c"
    case .compare: "n"
    case .req: mode == .stream ? "s" : "f"
    }
  }
}

/// How one REQ (one chunk of a request) ended.
public enum ChunkEnd: Hashable, Sendable {
  case eose(hints: [EOSEHint]?)
  case counted(CountResult)
  /// A comparison went through: every matching event that was missing here came, and the relay says that it has these of
  /// the known ones, too. `rest`: from this second down it may have more than it said (`Comparison.rest`).
  case compared(held: [EventID], rest: Int64?)
  /// No relay progress within the EOSE idle timeout: what arrived is partial.
  case timedOut
  case closed(RelayReason)
  /// The connection went away before the end.
  case interrupted
  /// Refused before or without a CLOSED: at planning, by a NOTICE naming it, or because AUTH could not complete.
  case refused(String)
  case cancelled

  public var isEOSE: Bool {
    if case .eose = self { return true }
    return false
  }
}

/// How a whole request ended: one end per chunk, in chunk order.
public struct RequestOutcome: Hashable, Sendable {
  public var ends: [ChunkEnd]

  public init(ends: [ChunkEnd]) {
    self.ends = ends
  }

  /// Every chunk ended with EOSE (the answer is whole as far as the relay's EOSE goes; not proof of completeness).
  public var allEOSE: Bool { !ends.isEmpty && ends.allSatisfy(\.isEOSE) }

  /// Every chunk ended with EOSE carrying the NIP-67 `finish` hint.
  public var allFinish: Bool {
    allEOSE
      && ends.allSatisfy { end in
        if case .eose(let hints) = end { return hints?.contains(.finish) ?? false }
        return false
      }
  }

  /// Hints of all chunks.
  public var hints: Set<EOSEHint> {
    ends.reduce(into: []) { result, end in
      if case .eose(let hints) = end { result.formUnion(hints ?? []) }
    }
  }
}

/// Something worth showing in relay diagnostics.
public enum RelayDiagnostic: Hashable, Sendable {
  case notice(String)
  case closed(subscriptionID: String, RelayReason)
  /// A NOTICE that named a request we sent; the request ended as refused.
  case requestRefusedByNotice(RequestID, String)
  case planningRefused(RequestID, PlanningError)
  case eventOutsideFilter(subscriptionID: String, EventID)
  case concurrencyCapLearned(Int)
  case rateLimited(operation: String, retryAfter: Interval)
  case relayClassLearned(RelayClass)
  case filterShapeRefused(FilterShape, count: Int)
  case publishRejected(EventID, RelayReason)
  case authUnavailable(String)
}

public enum RequestTimer: Hashable, Sendable {
  /// EOSE idle timeout of one subscription.
  case eoseIdle(subscriptionID: String)
  /// The earliest queued item that waits for a rate-limit delay.
  case retry
  /// The relay's OK for the event on its way.
  case publishAnswer
}

public enum RequestInput: Hashable, Sendable {
  case submit(RequestSpec)
  case cancel(RequestID)
  case publish(Event)
  /// The event is not sent any more, nor again on the next connection; an answer to it is not reported.
  case withdraw(EventID)
  case connected
  case disconnected
  /// A connection attempt failed: one-shot requests that were waiting for it end as interrupted.
  case connectAttemptFailed
  /// Nobody connects for a while (`ConnectionHold`).
  case connectionHeld
  /// The relay closed with code 4000: every request ends, and later ones end at once.
  case closedForGood
  case received(RelayMessage)
  case timer(RequestTimer)
  case information(RelayInformation)
  case restoreLearned(LearnedLimits)
  /// AUTH succeeded: replay the messages refused with `auth-required`, once.
  case replayAfterAuth
  /// AUTH cannot complete: end the refused messages.
  case failAwaitingAuth(reason: String, forNow: Bool = false)
  /// Whether reads of direct messages wait for AUTH from now on (`RequestMachine.holdsMessages`).
  case holdMessages(Bool)
}

/// A relay's `rate-limited` answer to a request: the delay the relay gave (NIP-01 has none; a relay may add one, in
/// milliseconds; as it came, so untrusted), and how long the transport waits before it sends one of that type again (the
/// relay's delay up to `RequestConfig.relayDelayCap`, never less than the ladder's step).
public struct RateLimit: Hashable, Sendable {
  public let relayDelay: Interval?
  public let wait: Interval

  public init(relayDelay: Interval?, wait: Interval) {
    self.relayDelay = relayDelay
    self.wait = wait
  }
}

public enum RequestCommand: Hashable, Sendable {
  case send(ClientMessage)
  case schedule(RequestTimer, at: Instant)
  case cancel(RequestTimer)
  case event(RequestID, Event)
  /// A stream reached EOSE (`.eose`) or its idle timeout (`.timedOut`, partial); it stays open.
  case caughtUp(RequestID, ChunkEnd)
  /// Every chunk of a stream has its subscription open and answered with EOSE since it was last sent: from here on the
  /// relay sends each new matching event it accepts. Reported again after a chunk was sent again and answered. With the
  /// NIP-67 hints of those EOSEs (`auth`: the relay may have sent an unauthenticated reader less).
  case streamServed(RequestID, [EOSEHint])
  /// A chunk of a stream stopped being served: the relay closed it (`CLOSED`, with its reason, whether the chunk is sent
  /// again later or ends), a NOTICE closed it (the NOTICE's text), or the connection went away (nil). What the relay
  /// accepted until it is sent again and answered never reaches this stream.
  case streamInterrupted(RequestID, RelayReason?)
  /// A request ended for good: a fetch or count after all its chunks, a stream when closed, refused or cancelled.
  case finished(RequestID, RequestOutcome)
  /// The relay closed a chunk of the request `rate-limited`: the chunk is sent again after the wait (`RateLimit`), and
  /// the request goes on; a caller that keeps a request's history (a gap fill's stop log) learns it here.
  case rateLimited(RequestID, RateLimit)
  /// The relay closed a chunk of the request (`CLOSED`) for a reason the transport answers by sending it again: too many
  /// subscriptions, or `auth-required` before the AUTH answer; the request goes on. A caller that keeps a request's
  /// history learns it here (`rateLimited` reports a `rate-limited` one; a CLOSED that ends the chunk ends it in
  /// `finished`).
  case closedAndRetried(RequestID, RelayReason)
  case published(EventID, accepted: Bool, reason: RelayReason)
  /// A message was refused with `auth-required` and is held for the AUTH machine.
  case authRequired
  case diagnostic(RelayDiagnostic)
  case persistLearned(LearnedLimits)
  /// Whether anything needs the connection.
  case demand(Bool)
  /// A question or an event that went out at this moment ran into its time limit.
  case unanswered(since: Instant)
}

public struct RequestConfig: Hashable, Sendable {
  /// EOSE idle timeout: only relay progress (an EVENT for the subscription) restarts it.
  public var eoseIdleTimeout: Interval = .seconds(12)
  /// First step of the rate ladder when the relay gives no delay.
  public var rateBase: Interval = .seconds(1)
  public var rateCap: Interval = .seconds(60)
  /// The longest a relay's own `rate-limited` delay is waited out. Its number is untrusted: one near `Int64.max` would
  /// wrap into the past and send the same message again at once, for ever, and one of years would hold it for good.
  public var relayDelayCap: Interval = .hours(1)
  /// Concurrency refusals ("too many subscriptions") one subscription may get before it ends: each one lowers the cap
  /// and waits longer (rate base, doubling, up to the rate cap), so a relay that refuses even one subscription is not
  /// asked forever. Five sends cover a busy relay freeing a slot within about 15 s.
  public var concurrencyRefusalLimit = 5
  /// A stream that stayed open this long after its EOSE was served: a concurrency refusal after that starts its count
  /// over. A relay that answers EOSE and then closes the stream for concurrency at once (every time) still reaches
  /// `concurrencyRefusalLimit` and the stream ends, instead of a REQ every second forever. A minute is longer than the
  /// whole refusal ladder (1 + 2 + 4 + 8 s), so the ladder alone can never reset it; a relay that keeps a stream open
  /// for a minute each time gets at most one REQ a minute.
  public var concurrencyRefusalsForgivenAfter: Interval = .seconds(60)
  /// How long the relay may take to answer an event before it counts as not taken.
  public var publishTimeout: Interval = .seconds(30)
  /// How often one event may fail to get through (the connection dropped before its OK or could not be made) before it
  /// is reported as not taken. Whoever sent it decides when to try again: a relay that drops every connection would
  /// otherwise be sent the same events for ever.
  public var publishAttempts = 3
  /// How often one event is sent to a relay that takes no more for the moment, before it is reported with the relay's
  /// words. Relays count what they refuse too, and some ban for it, so the one who sent it waits.
  public var limitedPublishAttempts = 1
  /// Prefix of the subscription ids this machine generates.
  public var subscriptionPrefix = "rc-"

  public init() {}
}
