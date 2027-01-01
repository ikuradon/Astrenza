import Foundation
import Testing

@testable import HTTPFetch

/// In the suite of the loads: they share the stub.
extension PublicHTTPSLoaderTests {
  /// A server the user named: the headers go to it and nowhere else, and a refusal says why.
  @Test func aServerIsAskedWithHeadersAndEveryStatusIsAnAnswer() async throws {
    StubHTTPS.reset([
      "media.example.com": .body(
        status: 200, headers: ["Content-Type": "image/webp", "Picture-Size": "40x30", "Set-Cookie": "a=b"],
        Data("a picture".utf8)),
      "refuses.example.com": .body(status: 401, headers: ["X-Reason": "pass"], Data("{}".utf8)),
      "moved.example.com": .redirect(to: "https://media.example.com/v1/picture"),
      "long.example.com": .endless,
    ])
    let loader = Self.loader()
    func ask(_ host: String) async throws -> HTTPSResource {
      try await loader.ask(
        try Self.url("https://\(host)/v1/picture"), headers: ["Authorization": "Nostr pass", "Accept": "image/webp"],
        reading: ["Picture-Size", "X-Reason"], maximumSize: 1_024)
    }
    let answer = try await ask("media.example.com")
    #expect(answer.status == 200 && answer.body == Data("a picture".utf8))
    #expect(answer.headers == ["picture-size": "40x30"])
    let request = try #require(StubHTTPS.requests.first)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Nostr pass")
    #expect(request.value(forHTTPHeaderField: "Accept") == "image/webp" && request.httpMethod == "GET")
    let refusal = try await ask("refuses.example.com")
    #expect(refusal.status == 401 && refusal.headers == ["x-reason": "pass"] && refusal.body.isEmpty)

    await #expect(throws: HTTPSLoadError.redirectRefused) { _ = try await ask("moved.example.com") }
    await #expect(throws: HTTPSLoadError.tooLarge) { _ = try await ask("long.example.com") }
    await #expect(throws: HTTPSLoadError.notAPublicHost) { _ = try await ask("nas.local") }
    #expect(
      StubHTTPS.requests.compactMap(\.url?.host) == [
        "media.example.com", "refuses.example.com", "moved.example.com", "long.example.com",
      ])
  }

  /// What is sent goes to the server that was named, or nowhere, like the headers.
  @Test func aQuestionInJSONIsPosted() async throws {
    StubHTTPS.reset([
      "media.example.com": .body(status: 200, headers: ["Content-Type": "application/json"], Data("[]".utf8)),
      "moved.example.com": .redirect(to: "https://media.example.com/v1/facts"),
    ])
    let (loader, json) = (Self.loader(), Data(#"{"a":1}"#.utf8))
    func ask(_ host: String) async throws -> HTTPSResource {
      try await loader.ask(
        try Self.url("https://\(host)/v1/facts"), headers: ["Authorization": "Nostr pass"], json: json, reading: [],
        maximumSize: 1_024)
    }
    #expect(try await ask("media.example.com").body == Data("[]".utf8))
    let request = try #require(StubHTTPS.requests.first)
    #expect(request.httpMethod == "POST" && request.httpBodyStream.map(Self.read) == json)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Nostr pass")
    await #expect(throws: HTTPSLoadError.redirectRefused) { _ = try await ask("moved.example.com") }
    #expect(StubHTTPS.requests.compactMap(\.url?.host) == ["media.example.com", "moved.example.com"])
  }

  /// A push server says in the body why it refuses, and takes more methods than the others.
  @Test func aCallBringsTheReasonOfARefusal() async throws {
    StubHTTPS.reset([
      "push.example.com": .body(status: 409, headers: ["Retry-After": "60"], Data(#"{"error":"generation"}"#.utf8)),
      "moved.example.com": .redirect(to: "https://push.example.com/v1"),
    ])
    let (loader, json) = (Self.loader(), Data(#"{"a":1}"#.utf8))
    func call(_ method: String, _ host: String, _ json: Data? = nil) async throws -> HTTPSResource {
      let url = try Self.url("https://\(host)/v1")
      return try await loader.call(
        HTTPSCall(method, url, headers: ["Authorization": "Bearer token"], json: json), reading: ["Retry-After"],
        maximumSize: 1_024)
    }
    let answer = try await call("PATCH", "push.example.com", json)
    #expect(answer.status == 409 && answer.body == Data(#"{"error":"generation"}"#.utf8))
    #expect(answer.headers == ["retry-after": "60"])
    _ = try await call("DELETE", "push.example.com")
    #expect(StubHTTPS.requests.map(\.httpMethod) == ["PATCH", "DELETE"])
    #expect(StubHTTPS.requests.first?.httpBodyStream.map(Self.read) == json)
    await #expect(throws: HTTPSLoadError.redirectRefused) { _ = try await call("POST", "moved.example.com", json) }
  }

  /// Time for the body counts only once the answer began: a silent server is given up at the first limit, a slow line
  /// is not.
  @Test func aSlowAnswerHasMoreTimeThanNone() async throws {
    StubHTTPS.reset(["silent.example.com": .silent, "slow.example.com": .endless])
    let loader = PublicHTTPSLoader(
      userAgent: "Astrenza/0.1", timeout: 20, bodyTimeout: 2, protocolClasses: [StubHTTPS.self],
      resolver: StubResolver(), deadline: { try? await Task.sleep(for: .milliseconds(300)) })
    func seconds(_ host: String) async throws -> Duration {
      let start = ContinuousClock.now
      let url = try Self.url("https://\(host)/a")
      await #expect(throws: HTTPSLoadError.timedOut) {
        _ = try await loader.ask(url, headers: [:], reading: [], maximumSize: 1 << 40)
      }
      return ContinuousClock.now - start
    }
    let silent = try await seconds("silent.example.com")
    #expect(try await seconds("slow.example.com") >= .seconds(2) && silent < .seconds(2))
    #expect(loader.sessionConfiguration.timeoutIntervalForResource == 22)
  }
}
