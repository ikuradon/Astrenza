import NostrCrypto
import NostrKit
import RelayCore

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  /// How a fake relay behaves. Everything off by default: a plain NIP-01 relay that answers every REQ in full.
  public struct FakeRelayConfig: Hashable, Sendable {
    public var url: RelayURL
    /// Advertised in `information` and enforced: a REQ over it is closed with `tooManyText`.
    public var maxSubscriptions: Int?
    /// Advertised in `information` and enforced (a value below 1 is advertised but means no limit).
    public var maxLimit: Int?
    /// Advertised in `information` and enforced (below 1: no limit): a longer message is answered with a NOTICE and otherwise ignored.
    public var maxMessageLength: Int?
    /// Returns at most this many events per filter without saying so, whatever `limit` asks for.
    public var silentCap: Int?
    /// Events per filter when the filter has no `limit`.
    public var defaultLimit = 500
    /// Sends NIP-67 hints: `finish` when every filter got all it matched, `more` otherwise.
    public var sendsHints = false
    public var authRequiredForReads = false
    public var authRequiredForWrites = false
    /// Sends an AUTH challenge as soon as a connection opens.
    public var challengeOnConnect = false
    /// Leaves direct messages (kinds 4 and 1059) out for a reader who did not authenticate, without a word.
    public var withholdsMessages = false
    /// Every this-many-th REQ is closed with `rate-limited` and `rateLimitParams`.
    public var rateLimitEvery: Int?
    public var rateLimitParams: String?
    /// Sends an unrelated NOTICE after every this-many client messages.
    public var unrelatedNoticeEvery: Int?
    /// Message types answered with a NOTICE for an unknown message (for example `COUNT`).
    public var unknownMessageTypes: Set<String> = []
    /// Closes every REQ with this reason.
    public var refuseAllReason: String?
    /// Opens REQs but never answers them.
    public var neverAnswer = false
    /// Serves no REQ that ends before this second: closes it with `olderReason`, or never answers it when that is nil.
    public var servesFrom: Int64?
    public var olderReason: String?
    /// Drops the connection after this many client messages (per connection).
    public var dropAfterMessages: Int?
    public var dropCloseCode = 1006
    public var tooManyText = "error: too many subscriptions"
    /// Events that reach the relay just before it answers its n-th REQ (counted from 1 over the relay's life): an event
    /// published by someone else, or delivered late, between two pages.
    public var lateEvents: [Int: [Event]] = [:]
    /// Events sent with the answer to every REQ, whatever its filters: a relay that pushes what nobody asked for.
    public var unaskedEvents: [Event] = []
    public var search = FakeSearch()
    public var postLimit: FakePostLimit?
    /// Compares sets (NIP-77), advertised in `information`. Nil: it does not, and says so to who tries.
    public var comparison: FakeComparison?

    public init(url: RelayURL) {
      self.url = url
    }

    public var information: RelayInformation {
      var information = RelayInformation(
        maxSubscriptions: maxSubscriptions, maxLimit: maxLimit, maxMessageLength: maxMessageLength)
      information.compares = comparison != nil
      return information
    }
  }

  /// How a fake relay answers a search (NIP-50), which no two relays do alike.
  public struct FakeSearch: Hashable, Sendable {
    /// Newest first, within the relay's limits, and new posts go out while the search stays open; else in the order the
    /// events were stored, which stands for a ranking of the relay's own, and nothing new.
    public var isByTime = false
    /// Closes every search with this once it answered it.
    public var endReason: String?
    /// Closes every search with this at once.
    public var refusal: String?

    public init() {}

    /// Whether the relay finds the event, by its text alone.
    static func finds(_ event: Event, for filter: Filter) -> Bool {
      filter.search.map { filter.admits(event) && event.content.contains($0) } ?? false
    }
  }

  /// How many events a fake relay takes: so many at once, then a few more after each step of time.
  public struct FakePostLimit: Hashable, Sendable {
    public var saved: Int
    public var more: Int
    /// Milliseconds.
    public var every: Int64
    /// What it says to each one over the limit.
    public var words: String

    public init(saved: Int, more: Int, every: Int64, words: String = "rate-limited: slow down") {
      (self.saved, self.more, self.every, self.words) = (saved, more, every, words)
    }
  }

  /// What a fake relay does with one client message: messages to send back, in order, and whether it then drops the
  /// connection (with a close code).
  public struct FakeRelayOutput: Hashable, Sendable {
    public var messages: [RelayMessage] = []
    public var closeCode: Int?

    public init(messages: [RelayMessage] = [], closeCode: Int? = nil) {
      self.messages = messages
      self.closeCode = closeCode
    }
  }

  /// An in-memory NIP-01 relay over NostrKit filter matching, with NIP-42 AUTH, NIP-45 COUNT, NIP-67 hints and the faults
  /// decision 0002 names (pure test support; no I/O). One connection at a time.
  public struct FakeRelay: Hashable, Sendable {
    public var config: FakeRelayConfig
    public private(set) var events: [Event] = []
    public private(set) var connected = false
    public private(set) var subscriptions: [String: [Filter]] = [:]
    public private(set) var challenge: String?
    public private(set) var authenticated: Set<PublicKey> = []
    /// Every AUTH event received, valid or not.
    public private(set) var authEventsReceived: [Event] = []
    /// AUTH events that arrived before this relay refused anything with `auth-required` on their connection.
    public private(set) var unpromptedAuths = 0
    /// The most subscriptions open at once, and REQs that would have gone over `maxSubscriptions`.
    public private(set) var peakSubscriptions = 0
    public private(set) var overLimitREQs = 0
    public private(set) var reqCount = 0
    private var refusedForAuth = false
    private var challengeSent = false
    private var connectionNumber = 0
    private var messagesOnConnection = 0
    private var messagesTotal = 0
    private var clock: Int64 = 0
    /// What is left of `FakeRelayConfig.postLimit`, and when it was last filled up.
    private var postsLeft: Int?
    private var filledAt: Int64 = 0
    /// Events turned down by the post limit.
    public private(set) var limitedPosts = 0
    /// The comparisons open now, each with what it holds of the filter.
    var comparisons: [String: Negentropy] = [:]

    public init(config: FakeRelayConfig, events: [Event] = []) {
      self.config = config
      self.events = events
    }

    /// Stores events without sending them anywhere (the relay's history).
    public mutating func store(_ new: [Event]) {
      events += new.filter { event in !events.contains { $0.id == event.id } }
    }

    public mutating func connect() -> [RelayMessage] {
      connected = true
      connectionNumber += 1
      messagesOnConnection = 0
      subscriptions = [:]
      authenticated = []
      refusedForAuth = false
      challenge = "challenge-\(config.url.string.utf8.count)-\(connectionNumber)"
      challengeSent = config.challengeOnConnect
      return config.challengeOnConnect ? [.auth(challenge: challenge ?? "")] : []
    }

    public mutating func disconnect() {
      connected = false
      subscriptions = [:]
      comparisons = [:]
    }

    /// A new event from elsewhere: stored and sent to every live subscription it matches.
    public mutating func publish(_ event: Event) -> [RelayMessage] {
      guard !events.contains(where: { $0.id == event.id }) else { return [] }
      events.append(event)
      return subscriptions.keys.sorted().compactMap { id in
        subscriptions[id]?.contains { $0.matches(event) || config.search.isByTime && FakeSearch.finds(event, for: $0) }
          == true ? .event(subscriptionID: id, event: event) : nil
      }
    }

    /// `at`: the relay's clock in milliseconds, which its post limit runs by.
    public mutating func receive(_ message: ClientMessage, at time: Int64 = 0) -> FakeRelayOutput {
      guard connected else { return FakeRelayOutput() }
      clock = time
      messagesOnConnection += 1
      messagesTotal += 1
      if let limit = config.dropAfterMessages, messagesOnConnection > limit {
        disconnect()
        return FakeRelayOutput(closeCode: config.dropCloseCode)
      }
      var output = FakeRelayOutput()
      if let maxLength = config.maxMessageLength, maxLength > 0, ((try? message.encoded().count) ?? 0) > maxLength {
        output.messages = [.notice("error: message too large")]
      } else if config.unknownMessageTypes.contains(message.type) {
        output.messages = [.notice("ERROR: unknown message type \(message.type)")]
      } else {
        output.messages = answer(message)
      }
      if config.comparison == .breaksOff, message.type.hasPrefix("NEG") {
        disconnect()
        return FakeRelayOutput(closeCode: config.dropCloseCode)
      }
      if let every = config.unrelatedNoticeEvery, messagesTotal % every == 0 {
        output.messages.append(.notice("synthetic notice \(messagesTotal): nothing to do with you"))
      }
      return output
    }

    private mutating func answer(_ message: ClientMessage) -> [RelayMessage] {
      switch message {
      case .req(let id, let filters): return req(id, filters)
      case .close(let id):
        subscriptions[id] = nil
        return []
      case .event(let event): return write(event)
      case .auth(let event): return auth(event)
      case .count(let id, let filters): return count(id, filters)
      case .negOpen, .negMsg, .negClose: return compare(message)
      }
    }

    private mutating func req(_ id: String, _ filters: [Filter]) -> [RelayMessage] {
      reqCount += 1
      if let late = config.lateEvents[reqCount] { store(late) }
      if let reason = config.refuseAllReason { return [.closed(subscriptionID: id, reason: RelayReason(reason))] }
      if let every = config.rateLimitEvery, reqCount % every == 0 {
        return [
          .closed(subscriptionID: id, reason: RelayReason("rate-limited: slow down", params: config.rateLimitParams))
        ]
      }
      if let from = config.servesFrom, filters.allSatisfy({ $0.until.map { $0 < from } ?? false }) {
        return config.olderReason.map { [.closed(subscriptionID: id, reason: RelayReason($0))] } ?? []
      }
      let replacing = subscriptions[id] != nil
      if let max = config.maxSubscriptions, !replacing, subscriptions.count >= max {
        overLimitREQs += 1
        return [.closed(subscriptionID: id, reason: RelayReason(config.tooManyText))]
      }
      if config.authRequiredForReads, authenticated.isEmpty {
        refusedForAuth = true
        return challengeOnce() + [.closed(subscriptionID: id, reason: RelayReason("auth-required: sign in to read"))]
      }
      let isSearch = filters.contains { $0.search != nil }
      if isSearch, let reason = config.search.refusal {
        return [.closed(subscriptionID: id, reason: RelayReason(reason))]
      }
      subscriptions[id] = filters
      peakSubscriptions = max(peakSubscriptions, subscriptions.count)
      if config.neverAnswer { return [] }
      let messages = answer(id, filters)
      guard isSearch, let reason = config.search.endReason else { return messages }
      subscriptions[id] = nil
      return messages + [.closed(subscriptionID: id, reason: RelayReason(reason))]
    }

    /// A relay that held its REQs (`neverAnswer`) answers them now, as it would have at once, and every later one at
    /// once: a relay that answers late.
    public mutating func answerHeld() -> [RelayMessage] {
      config.neverAnswer = false
      return subscriptions.keys.sorted().flatMap { answer($0, subscriptions[$0] ?? []) }
    }

    private func answer(_ id: String, _ filters: [Filter]) -> [RelayMessage] {
      var (matched, complete) = stored(matching: filters)
      if config.withholdsMessages, authenticated.isEmpty { matched.removeAll { [4, 1059].contains($0.kind) } }
      let hints: [EOSEHint]? = config.sendsHints ? [complete ? .finish : .more] : nil
      let unasked = config.unaskedEvents.filter { event in !matched.contains { $0.id == event.id } }
      return (matched + unasked).map { .event(subscriptionID: id, event: $0) } + [
        .eose(subscriptionID: id, hints: hints)
      ]
    }

    /// Stored events for the filters, newest first (ties by lower id first, NIP-01), each filter limited by its `limit`, the
    /// relay's `max_limit` and the silent cap; and whether every filter got everything it matched. A search (NIP-50)
    /// alone: the events holding its text, in the order `FakeSearch` says.
    public func stored(matching filters: [Filter]) -> ([Event], Bool) {
      if let filter = filters.first, filter.search != nil, !config.search.isByTime {
        let found = events.filter { FakeSearch.finds($0, for: filter) }
        return (Array(found.prefix(filter.limit ?? config.defaultLimit)), false)
      }
      var chosen: [EventID: Event] = [:]
      var complete = true
      for filter in filters {
        let matching = events.filter { filter.matches($0) || FakeSearch.finds($0, for: filter) }
          .sorted(by: Event.listedBefore)
        var count = filter.limit ?? config.defaultLimit
        if let maxLimit = config.maxLimit, maxLimit > 0 { count = min(count, maxLimit) }
        if let cap = config.silentCap { count = min(count, cap) }
        if matching.count > count { complete = false }
        for event in matching.prefix(count) { chosen[event.id] = event }
      }
      let ordered = chosen.values.sorted(by: Event.listedBefore)
      return (ordered, complete)
    }

    private mutating func write(_ event: Event) -> [RelayMessage] {
      if config.authRequiredForWrites, authenticated.isEmpty {
        refusedForAuth = true
        return challengeOnce()
          + [.ok(eventID: event.id, accepted: false, reason: RelayReason("auth-required: sign in to write"))]
      }
      guard event.verify().isValid else {
        return [.ok(eventID: event.id, accepted: false, reason: RelayReason("invalid: bad signature"))]
      }
      if let limit = config.postLimit, !takesPost(within: limit) {
        limitedPosts += 1
        return [.ok(eventID: event.id, accepted: false, reason: RelayReason(limit.words))]
      }
      let duplicate = events.contains { $0.id == event.id }
      let fanOut = publish(event)
      return [.ok(eventID: event.id, accepted: true, reason: RelayReason(duplicate ? "duplicate: have it" : ""))]
        + fanOut
    }

    private mutating func takesPost(within limit: FakePostLimit) -> Bool {
      let steps = (clock - filledAt) / limit.every
      filledAt += steps * limit.every
      let left = min(limit.saved, (postsLeft ?? limit.saved) + Int(min(steps, Int64(limit.saved))) * limit.more)
      postsLeft = max(0, left - 1)
      return left > 0
    }

    /// A relay that did not challenge on connect sends its challenge with the first refusal.
    private mutating func challengeOnce() -> [RelayMessage] {
      guard !challengeSent else { return [] }
      challengeSent = true
      return [.auth(challenge: challenge ?? "")]
    }

    private mutating func auth(_ event: Event) -> [RelayMessage] {
      authEventsReceived.append(event)
      if !refusedForAuth { unpromptedAuths += 1 }
      let tag = { (name: String) in event.tags.first { $0.name == name }?.value }
      guard event.kind == AuthTemplate.kind, event.verify().isValid else {
        return [.ok(eventID: event.id, accepted: false, reason: RelayReason("invalid: not a valid AUTH event"))]
      }
      guard let challenge, tag("challenge") == challenge, tag("relay") == config.url.string else {
        return [.ok(eventID: event.id, accepted: false, reason: RelayReason("invalid: wrong challenge or relay"))]
      }
      authenticated.insert(event.pubkey)
      return [.ok(eventID: event.id, accepted: true, reason: RelayReason(""))]
    }

    private mutating func count(_ id: String, _ filters: [Filter]) -> [RelayMessage] {
      if config.neverAnswer { return [] }
      let dmKinds: Set<Int> = [4, 1059]
      // Like relays that refuse COUNT filters that could match DMs, also without kinds.
      if filters.contains(where: { $0.kinds.map { !dmKinds.isDisjoint(with: $0) } ?? true }) {
        return [.closed(subscriptionID: id, reason: RelayReason("blocked: COUNT may not match DM kinds"))]
      }
      let matching = Set(events.filter { event in filters.contains { $0.matches(event) } }.map(\.id))
      return [.count(subscriptionID: id, result: CountResult(count: matching.count))]
    }
  }
#endif
