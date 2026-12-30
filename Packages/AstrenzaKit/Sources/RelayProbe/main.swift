import Foundation
import HTTPFetch
import NostrKit
import RelayCore
import RelayPool

// The local live relay probe (decision 0002, R10: local tier only, never in CI). It opens one read-only connection to
// each bootstrap relay through the shell's own transport and NIP-11 fetcher, and checks: the NIP-11 document, the
// WebSocket open, one REQ that matches nothing answered by EOSE, a ping answered by a pong, and the close. No key, no
// AUTH, no write. It prints relay names, pass or fail and timings only, never relay content, and writes no file.
//
//   swift run relay-probe [wss://relay ...]     (default: the bootstrap relays)

let bootstrapRelays = [
  "wss://yabu.me", "wss://relay-jp.nostr.wirednet.jp", "wss://r.kojira.io", "wss://relay.damus.io", "wss://nos.lol",
  "wss://relay.primal.net", "wss://purplepag.es",
]
let stepTimeout: Duration = .seconds(10)
let configuration = RelayPoolConfiguration(seed: 0)

/// One step's outcome: its time, or why it failed (a category, never relay text).
struct Step {
  let name: String
  let milliseconds: Int?
  let failure: String?

  var cell: String {
    if let failure { return "\(name) FAIL (\(failure)\(milliseconds.map { " after \($0)ms" } ?? ""))" }
    return "\(name) \(milliseconds ?? 0)ms"
  }
}

struct RelayResult {
  let relay: String
  let steps: [Step]

  var passed: Bool { steps.allSatisfy { $0.failure == nil } }
}

/// The connection's events and step timeouts in one ordered stream.
enum Inbound: Sendable {
  case event(TransportEvent)
  case timeout(Int)
}

/// Waits for events of one connection with a timeout per wait.
final class Inbox: Sendable {
  let stream: AsyncStream<Inbound>
  let continuation: AsyncStream<Inbound>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(of: Inbound.self)
  }

  /// The first event `accept` turns into a result, or the failure: the timeout or the end of the connection.
  func next<Result>(
    _ iterator: inout AsyncStream<Inbound>.Iterator, wait: Int, accept: (TransportEvent) -> Result?
  ) async -> Swift.Result<Result, ProbeFailure> {
    let continuation = continuation
    let timer = Task {
      try await Task.sleep(for: stepTimeout)
      continuation.yield(.timeout(wait))
    }
    defer { timer.cancel() }
    while let inbound = await iterator.next() {
      switch inbound {
      case .timeout(let fired) where fired == wait: return .failure(ProbeFailure("timed out"))
      case .timeout: continue
      case .event(let event):
        if let result = accept(event) { return .success(result) }
        if case .closed(let end) = event {
          let status = end.status.map { ", HTTP \($0)" } ?? ""
          return .failure(ProbeFailure("closed, code \(end.code.map(String.init) ?? "none")\(status)"))
        }
      }
    }
    return .failure(ProbeFailure("ended"))
  }
}

struct ProbeFailure: Error {
  let text: String

  init(_ text: String) {
    self.text = text
  }
}

extension Swift.Result {
  var failureText: String? {
    if case .failure(let failure as ProbeFailure) = self { failure.text } else { nil }
  }

  var value: Success? { try? get() }
}

func elapsed(since start: ContinuousClock.Instant) -> Int {
  let duration = ContinuousClock.now - start
  return Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
}

func reasonCategory(_ reason: RelayReason) -> String {
  guard let prefix = reason.prefix else { return "closed without a prefix" }
  if case .other = prefix { return "closed: other prefix" }
  return "closed: \(prefix)"
}

func probeInformation(_ relay: RelayURL) async -> Step {
  let start = ContinuousClock.now
  do {
    _ = try await URLSessionInformationFetcher(userAgent: configuration.userAgent).fetch(relay)
    return Step(name: "nip11", milliseconds: elapsed(since: start), failure: nil)
  } catch let error as URLSessionInformationFetcher.FetchError {
    return Step(name: "nip11", milliseconds: nil, failure: "\(error)")
  } catch let error as HTTPSLoadError {
    return Step(name: "nip11", milliseconds: nil, failure: "\(error)")
  } catch is NostrDecodingError {
    return Step(name: "nip11", milliseconds: nil, failure: "undecodable")
  } catch {
    return Step(name: "nip11", milliseconds: nil, failure: "unreachable")
  }
}

func probeSocket(_ relay: RelayURL, url: URL) async -> [Step] {
  let inbox = Inbox()
  var iterator = inbox.stream.makeAsyncIterator()
  let request = WebSocketRequest(
    url: url, userAgent: configuration.userAgent, maximumMessageSize: configuration.maximumMessageSize)
  let continuation = inbox.continuation
  let connection = URLSessionTransport().connect(request) { event in continuation.yield(.event(event)) }
  var steps: [Step] = []

  var start = ContinuousClock.now
  let opened = await inbox.next(&iterator, wait: 1) { event -> Void? in event == .opened ? () : nil }
  steps.append(Step(name: "open", milliseconds: elapsed(since: start), failure: opened.failureText))
  guard opened.value != nil else {
    connection.close(code: 1000)
    return steps
  }

  // A REQ that matches nothing, the shape of the core's dead-socket probe: no relay content comes back, only its end.
  let subscription = "probe-1"
  let nothing = EventID(bytes: Array(repeating: 0, count: 32)).map { [$0] } ?? []
  let req = ClientMessage.req(subscriptionID: subscription, filters: [Filter(ids: nothing, kinds: [0], limit: 1)])
  start = ContinuousClock.now
  connection.send(String(validating: (try? req.encoded()) ?? [], as: UTF8.self) ?? "")
  let end = await inbox.next(&iterator, wait: 2) { event -> String? in
    guard case .message(let bytes) = event, let message = try? RelayMessage(json: bytes) else { return nil }
    switch message {
    case .eose(let id, _) where id == subscription: return ""
    case .closed(let id, let reason) where id == subscription: return reasonCategory(reason)
    default: return nil
    }
  }
  let endFailure = end.value.map { $0.isEmpty ? nil : $0 } ?? end.failureText
  steps.append(Step(name: "eose", milliseconds: elapsed(since: start), failure: endFailure))
  if end.value == "" {
    let close = ClientMessage.close(subscriptionID: subscription)
    connection.send(String(validating: (try? close.encoded()) ?? [], as: UTF8.self) ?? "")
  }

  start = ContinuousClock.now
  connection.sendPing()
  let pong = await inbox.next(&iterator, wait: 3) { event -> Void? in event == .pong ? () : nil }
  steps.append(Step(name: "ping", milliseconds: elapsed(since: start), failure: pong.failureText))

  start = ContinuousClock.now
  connection.close(code: 1000)
  let closed = await inbox.next(&iterator, wait: 4) { event -> Void? in
    if case .closed = event { () } else { nil }
  }
  steps.append(Step(name: "close", milliseconds: elapsed(since: start), failure: closed.failureText))
  return steps
}

func probe(_ text: String) async -> RelayResult {
  guard let relay = RelayURL(normalizing: text), let url = URL(string: relay.string) else {
    return RelayResult(relay: text, steps: [Step(name: "url", milliseconds: nil, failure: "not a relay URL")])
  }
  async let information = probeInformation(relay)
  let socket = await probeSocket(relay, url: url)
  return RelayResult(relay: relay.string, steps: [await information] + socket)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let relays = arguments.isEmpty ? bootstrapRelays : arguments
let results = await withTaskGroup(of: RelayResult.self) { group in
  for relay in relays { group.addTask { await probe(relay) } }
  var results: [RelayResult] = []
  for await result in group { results.append(result) }
  return results
}

print("relay-probe: \(relays.count) relays, read-only, \(stepTimeout) per step")
for relay in relays {
  guard let result = results.first(where: { $0.relay == RelayURL(normalizing: relay)?.string ?? relay }) else {
    continue
  }
  let cells = result.steps.map(\.cell).joined(separator: ", ")
  print("\(result.passed ? "PASS" : "FAIL") \(result.relay): \(cells)")
}
let passed = results.count { $0.passed }
print("relay-probe: \(passed)/\(results.count) passed")
exit(passed == results.count ? 0 : 1)
