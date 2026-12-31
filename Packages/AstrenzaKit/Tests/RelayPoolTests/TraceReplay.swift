import AstrenzaCore
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import StoreCore

@testable import RelayPool

/// A hand-written relay conversation (decision 0002, "Assumptions": traces are written by hand in the shape of observed
/// messages, never captured, R12). The format is described in `Traces/README.md`.
struct RelayTrace {
  static let format = "astrenza-relay-trace/1"

  let name: String
  let relay: RelayURL
  let role: RelayRole
  let signer: Bool
  let account: TestSigner
  let information: RelayInformationDocument?
  let events: [String: Event]
  /// Forged copies share their original's id; output names the original.
  let forged: Set<String>
  let steps: [[String: Any]]

  init(json data: Data) throws {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw TraceError("not an object")
    }
    guard root["format"] as? String == Self.format else { throw TraceError("format must be \(Self.format)") }
    guard let name = root["name"] as? String,
      let relay = (root["relay"] as? String).flatMap(RelayURL.init(normalizing:))
    else { throw TraceError("name and a ws(s) relay are required") }
    self.name = name
    self.relay = relay
    role = try Self.role(root["role"] as? String ?? "own")
    signer = root["signer"] as? Bool ?? false
    account = TestSigner(label: root["account"] as? String ?? "trace-account")
    if let document = root["information"], !(document is NSNull) {
      information = try RelayInformationDocument(json: [UInt8](try JSONSerialization.data(withJSONObject: document)))
    } else {
      information = nil
    }
    let entries = root["events"] as? [String: [String: Any]] ?? [:]
    events = try Self.events(entries, account: account)
    forged = Set(entries.filter { $0.value["forge"] != nil }.keys)
    steps = root["steps"] as? [[String: Any]] ?? []
  }

  static func role(_ text: String) throws -> RelayRole {
    switch text {
    case "own": .own
    case "outbox": .outbox
    case "discovery": .discovery
    default: throw TraceError("unknown role \(text)")
    }
  }

  /// Synthetic events signed at load time by test signers (no key or id is written in a trace); tags may name
  /// `$account` and `$pubkey:<label>`. `forge` copies an event with a signature over another id.
  static func events(_ entries: [String: [String: Any]], account: TestSigner) throws -> [String: Event] {
    func resolved(_ text: String) -> String {
      if text == "$account" { return account.publicKey.hex }
      if text.hasPrefix("$pubkey:") { return TestSigner(label: String(text.dropFirst(8))).publicKey.hex }
      return text
    }
    var events: [String: Event] = [:]
    for (name, entry) in entries.sorted(by: { $0.key < $1.key }) where entry["forge"] == nil {
      let signer = TestSigner(label: entry["label"] as? String ?? "trace-author")
      let tags = (entry["tags"] as? [[String]] ?? []).map { Tag($0.map(resolved)) }
      guard let createdAt = (entry["created_at"] as? NSNumber)?.int64Value, let kind = entry["kind"] as? Int else {
        throw TraceError("event \(name) needs created_at and kind")
      }
      events[name] = signer.sign(
        createdAt: createdAt, kind: kind, tags: tags, content: entry["content"] as? String ?? "")
    }
    for (name, entry) in entries.sorted(by: { $0.key < $1.key }) {
      guard let original = (entry["forge"] as? String).flatMap({ events[$0] }) else { continue }
      let other = TestSigner(label: "trace-forger").sign(createdAt: original.createdAt, kind: 1, content: "forger")
      events[name] = Event(
        id: original.id, pubkey: original.pubkey, createdAt: original.createdAt, kind: original.kind,
        tags: original.tags, content: original.content, sig: other.sig)
    }
    return events
  }

  /// Replaces `$account`, `$pubkey:<label>`, `$<event>.id` and `$auth.id` (the id of the last AUTH event the client
  /// sent) in strings, recursively.
  func resolve(_ value: Any, auth: EventID? = nil) -> Any {
    switch value {
    case let text as String:
      if text == "$account" { return account.publicKey.hex }
      if text == "$auth.id", let auth { return auth.hex }
      if text.hasPrefix("$pubkey:") { return TestSigner(label: String(text.dropFirst(8))).publicKey.hex }
      if text.hasPrefix("$"), text.hasSuffix(".id"), let event = events[String(text.dropFirst().dropLast(3))] {
        return event.id.hex
      }
      return text
    case let array as [Any]: return array.map { resolve($0, auth: auth) }
    case let object as [String: Any]: return object.mapValues { resolve($0, auth: auth) }
    default: return value
    }
  }

  /// A relay frame: placeholders resolved, and `"$<event>"` replaced by that event's exact JSON.
  func frame(_ value: Any, auth: EventID? = nil) throws -> String {
    let data = try JSONSerialization.data(
      withJSONObject: resolve(value, auth: auth), options: [.sortedKeys, .withoutEscapingSlashes])
    var text = String(validating: data, as: UTF8.self) ?? ""
    for (name, event) in events {
      text = text.replacingOccurrences(of: "\"$\(name)\"", with: event.rawJSONString)
    }
    return text
  }
}

struct TraceError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

/// Plays a trace against a pool on fake I/O. Client actions are checked strictly in wire order; pool output is searched
/// forward, so a trace names only the output it cares about.
struct TraceReplayer {
  let trace: RelayTrace
  let bed = PoolTestBed()
  var key: SessionKey?
  /// Client actions and pool output already checked.
  var actionCursor = 0
  var outputCursor = 0
  var failures: [String] = []

  init(_ trace: RelayTrace) {
    self.trace = trace
    if let information = trace.information { bed.fetcher.set(information, for: trace.relay) }
  }

  mutating func run() async throws -> [String] {
    if trace.signer { await bed.pool.setSigner(TestAuthSigner(trace.account), for: trace.account.publicKey) }
    key = await bed.pool.openSession(relay: trace.relay, account: trace.account.publicKey, role: trace.role)
    await bed.pool.drain()
    for (index, step) in trace.steps.enumerated() {
      if let at = step["at"] as? NSNumber { await bed.advance(to: Instant(milliseconds: at.int64Value)) }
      let before = failures.count
      try await play(step)
      if failures.count > before { failures[before] = "step \(index + 1) \(describe(step)): " + failures[before] }
    }
    let unchecked = bed.transport.actions.dropFirst(actionCursor).map(\.description)
    if !unchecked.isEmpty { failures.append("unchecked client actions at the end: \(unchecked)") }
    if !failures.isEmpty {
      // The whole conversation, to fix the trace or the code without a debugger.
      failures.append("client actions:\n  " + bed.transport.actions.map(\.description).joined(separator: "\n  "))
      failures.append("pool output:\n  " + (await outputLines()).joined(separator: "\n  "))
    }
    return failures
  }

  /// One action per step (a dictionary has no order), besides `at` and `note`.
  private mutating func play(_ step: [String: Any]) async throws {
    let actions = step.filter { $0.key != "at" && $0.key != "note" }
    guard actions.count <= 1 else { throw TraceError("one action per step: \(actions.keys.sorted())") }
    guard let (action, value) = actions.first, let key else { return }
    if action.hasPrefix("expect_") {
      try await check(action, value)
    } else {
      try await drive(action, value, key: key)
    }
    await bed.pool.drain()
  }

  private mutating func drive(_ action: String, _ value: Any, key: SessionKey) async throws {
    switch action {
    case "submit": await bed.pool.submit(try request(value), to: key)
    case "cancel": await bed.pool.cancel(RequestID(value as? String ?? ""), on: key)
    case "relay": await bed.relay(try trace.frame(value, auth: lastAuth))
    case "relay_raw": await bed.relay(value as? String ?? "")
    case "transport": await bed.relay(try transportEvent(value))
    case "foreground": await bed.pool.setForeground(value as? Bool ?? true)
    case "path":
      let interfaces = value as? [String] ?? []
      await bed.pool.setNetworkPath(NetworkPathStatus(available: !interfaces.isEmpty, interfaces: interfaces))
    case "answer": await answer(value as? String == "allow" ? .allow : .deny)
    default: throw TraceError("unknown action \(action)")
    }
  }

  private mutating func check(_ action: String, _ value: Any) async throws {
    switch action {
    case "expect_client": expectClient(value)
    case "expect_quiet":
      let unchecked = bed.transport.actions.dropFirst(actionCursor).map(\.description)
      if !unchecked.isEmpty { failures.append("expected no client action, got \(unchecked)") }
    case "expect_output": await expectOutput(value as? String ?? "")
    case "expect_never": await expectNever(value as? String ?? "")
    default: throw TraceError("unknown check \(action)")
    }
  }

  private mutating func answer(_ answer: AuthAnswer) async {
    guard let question = await bed.pool.openAuthQuestions.last else {
      failures.append("no open AUTH question to answer")
      return
    }
    await bed.pool.answerAuth(question.id, answer)
  }

  /// The id of the last AUTH event the client sent.
  private var lastAuth: EventID? {
    bed.transport.sentTexts.reversed().lazy.compactMap { text -> EventID? in
      if case .auth(let event) = try? ClientMessage(json: Array(text.utf8)) { event.id } else { nil }
    }.first
  }

  private func request(_ value: Any) throws -> RequestSpec {
    guard let object = value as? [String: Any], let id = object["id"] as? String,
      let mode = (object["mode"] as? String).flatMap(RequestMode.init(rawValue:)),
      let filters = object["filters"] as? [Any]
    else { throw TraceError("bad submit \(value)") }
    let parsed = try filters.map { filter in
      try Filter(json: [UInt8](try JSONSerialization.data(withJSONObject: trace.resolve(filter))))
    }
    return RequestSpec(id: RequestID(id), mode: mode, filters: parsed)
  }

  private func transportEvent(_ value: Any) throws -> TransportEvent {
    switch value {
    case let text as String where text == "opened": return .opened
    case let text as String where text == "pong": return .pong
    case let object as [String: Any] where object["closed"] != nil:
      return .closed(code: (object["closed"] as? NSNumber)?.intValue)
    default: throw TraceError("unknown transport event \(value)")
    }
  }

  // MARK: - Client actions

  private mutating func expectClient(_ pattern: Any) {
    let actions = bed.transport.actions
    guard actionCursor < actions.count else {
      failures.append("expected client \(describe(pattern)), got nothing")
      return
    }
    let action = actions[actionCursor]
    actionCursor += 1
    let matches: Bool
    switch (action, pattern) {
    case (.open(_, let url), let text as String): matches = text == "open" && url == trace.relay.string
    case (.ping, let text as String): matches = text == "ping"
    case (.close(_, let code), let object as [String: Any]): matches = (object["close"] as? NSNumber)?.intValue == code
    case (.send(_, let text), let array as [Any]):
      let sent = try? JSONSerialization.jsonObject(with: Data(text.utf8))
      matches = sent.map { Self.matches(trace.resolve(array), $0) } ?? false
    default: matches = false
    }
    if !matches { failures.append("expected client \(describe(pattern)), got \(action)") }
  }

  /// JSON pattern matching: `"*"` matches any value; an object matches with exactly its keys, or with more when it has
  /// `"...": true`; numbers compare by value.
  static func matches(_ pattern: Any, _ value: Any) -> Bool {
    switch (pattern, value) {
    case (let text as String, _) where text == "*": return true
    case (let pattern as [Any], let value as [Any]):
      return pattern.count == value.count && zip(pattern, value).allSatisfy { matches($0, $1) }
    case (let pattern as [String: Any], let value as [String: Any]):
      let open = pattern["..."] as? Bool ?? false
      let keys = pattern.keys.filter { $0 != "..." }
      guard open || Set(keys) == Set(value.keys) else { return false }
      return keys.allSatisfy { key in value[key].map { matches(pattern[key] as Any, $0) } ?? false }
    case (let pattern as String, let value as String): return pattern == value
    case (let pattern as NSNumber, let value as NSNumber): return pattern == value
    default: return false
    }
  }

  // MARK: - Pool output

  private mutating func expectOutput(_ pattern: String) async {
    let lines = await outputLines()
    guard let found = lines.indices.dropFirst(outputCursor).first(where: { Self.matches(line: lines[$0], pattern) })
    else {
      failures.append("expected output \"\(pattern)\", got \(lines.dropFirst(outputCursor))")
      return
    }
    outputCursor = found + 1
  }

  private mutating func expectNever(_ pattern: String) async {
    let lines = await outputLines()
    if let line = lines.first(where: { Self.matches(line: $0, pattern) }) {
      failures.append("output \"\(pattern)\" must never appear, got \"\(line)\"")
    }
  }

  /// A pattern matches a line exactly, or as a prefix when it ends with `*`.
  static func matches(line: String, _ pattern: String) -> Bool {
    pattern.hasSuffix("*") ? line.hasPrefix(pattern.dropLast()) : line == pattern
  }

  func outputLines() async -> [String] {
    let named = trace.events.filter { !trace.forged.contains($0.key) }
    let names = Dictionary(named.map { ($0.value.id, $0.key) }, uniquingKeysWith: min)
    return await bed.events.map { TraceOutput.line($0, names: names) }
  }

  private func describe(_ value: Any) -> String {
    (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]))
      .flatMap { String(validating: $0, as: UTF8.self) } ?? "\(value)"
  }
}

/// One line per pool output, with events named as the trace names them.
enum TraceOutput {
  static func line(_ event: PoolEvent, names: [EventID: String]) -> String {
    requestLine(event, names: names) ?? connectionLine(event) ?? authLine(event) ?? "\(event)"
  }

  static func requestLine(_ event: PoolEvent, names: [EventID: String]) -> String? {
    func name(_ id: EventID) -> String { names[id] ?? "?\(id.hex.prefix(8))" }
    switch event {
    case .events(_, let request, let events): return "events \(request.raw) \(events.map { name($0.id) })"
    case .rejected(_, let request, let id, let result): return "rejected \(request.raw) \(name(id)) \(result)"
    case .caughtUp(_, let request, let end): return "caught_up \(request.raw) \(self.end(end))"
    case .streamServed(_, let request, let hints):
      return "stream_served \(request.raw)" + (hints.isEmpty ? "" : " (\(hints.map(hint).joined(separator: ",")))")
    case .streamInterrupted(_, let request, let reason):
      return "stream_interrupted \(request.raw) " + (reason.map { "(\($0.raw))" } ?? "connection")
    case .finished(_, let request, let outcome):
      return "finished \(request.raw) \(outcome.ends.map(end).joined(separator: ", "))"
    default: return nil
    }
  }

  static func connectionLine(_ event: PoolEvent) -> String? {
    switch event {
    case .diagnostic(_, let diagnostic): "diagnostic \(self.diagnostic(diagnostic))"
    case .health(_, let health): "health \(health)"
    case .connection(_, .undecodableFrame): "connection undecodable"
    case .connection(_, let note): "connection \(note)"
    case .information(_, let document): document == nil ? "information none" : "information"
    case .outage(let value): "outage \(value)"
    case .storeFailed(_, _, let reason): "store_failed \(reason)"
    case .status: "status"
    case .sessionClosed: "session_closed"
    default: nil
    }
  }

  static func authLine(_ event: PoolEvent) -> String? {
    switch event {
    case .authQuestion: "auth_question"
    case .authQuestionWithdrawn: "auth_question_withdrawn"
    case .authAnswerRemembered(_, let answer): "auth_answer_remembered \(answer)"
    case .authenticated: "authenticated"
    case .signerReady: "signer_ready"
    case .routeCannotServe(_, let reason): "route_cannot_serve \(reason)"
    case .dropped(let drop): "dropped \(drop)"
    default: nil
    }
  }

  static func end(_ end: ChunkEnd) -> String {
    switch end {
    case .eose(let hints): return "eose" + (hints.map { "(\($0.map(hint).joined(separator: ",")))" } ?? "")
    case .counted(let result): return "counted(\(result.count))"
    case .compared(let held, _): return "compared(\(held.count))"
    case .timedOut: return "timed_out"
    case .closed(let reason): return "closed(\(reason.raw))"
    case .interrupted: return "interrupted"
    case .refused(let reason): return "refused(\(reason))"
    case .cancelled: return "cancelled"
    }
  }

  static func hint(_ hint: EOSEHint) -> String {
    switch hint {
    case .finish: "finish"
    case .more: "more"
    case .auth: "auth"
    case .unknown(let text): text
    }
  }

  static func diagnostic(_ diagnostic: RelayDiagnostic) -> String {
    switch diagnostic {
    case .notice(let text): "notice(\(text))"
    case .closed(let id, let reason): "closed(\(id), \(reason.raw))"
    case .requestRefusedByNotice(let request, let text): "refused_by_notice(\(request.raw), \(text))"
    case .concurrencyCapLearned(let cap): "concurrency_cap(\(cap))"
    case .rateLimited(let operation, let retryAfter): "rate_limited(\(operation), \(retryAfter))"
    default: "\(diagnostic)"
    }
  }
}
