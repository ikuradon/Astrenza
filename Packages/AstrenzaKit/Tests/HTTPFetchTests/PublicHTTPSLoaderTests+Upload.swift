import Foundation
import Testing

@testable import HTTPFetch

/// In the suite of the loads: they share the stub.
extension PublicHTTPSLoaderTests {
  /// 201 is an upload's answer alone; what is sent never follows a redirect or reaches a host that is not public.
  @Test func anUploadIsPutToTheServerNamedAndNowhereElse() async throws {
    let created: StubHTTPS.Answer = .body(status: 201, headers: ["Content-Type": "application/json"], Data("{}".utf8))
    StubHTTPS.reset([
      "up.example.com": created, "moved.example.com": .redirect(to: "https://up.example.com/upload"),
      "long.example.com": .endless,
    ])
    let loader = Self.loader()
    let upload = HTTPSUpload(
      body: Data("a file".utf8), mediaType: "image/jpeg", headers: ["Authorization": "Nostr token"])
    let answer = try await loader.upload(
      upload, to: try Self.url("https://up.example.com/upload"), maximumSize: 1024)
    #expect(answer.body == Data("{}".utf8))
    let request = try #require(StubHTTPS.requests.first)
    #expect(request.httpMethod == "PUT" && StubHTTPS.requests.count == 1)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Nostr token")
    #expect(request.httpBodyStream.map(Self.read) == Data("a file".utf8))

    for (host, problem) in [
      ("moved.example.com", HTTPSLoadError.redirectRefused), ("long.example.com", .tooLarge),
      ("127.0.0.1", .notAPublicHost),
    ] {
      let url = try Self.url("https://\(host)/upload")
      await #expect(throws: problem, "\(host)") {
        // Somebody hears how much went up, as in the app: the task then has a delegate of its own.
        let hears: LoadProgress.Listener = { _ in }
        _ = try await LoadProgress.tell(hears) { () async throws(HTTPSLoadError) in
          try await loader.upload(upload, to: url, maximumSize: 1024)
        }
      }
    }
    #expect(StubHTTPS.requests.compactMap(\.url?.host) == ["up.example.com", "moved.example.com", "long.example.com"])
    await #expect(throws: HTTPSLoadError.status(201)) {
      _ = try await loader.load(try Self.url("https://up.example.com/a"), accept: "*/*", maximumSize: 1024)
    }
  }

  static func read(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data += buffer[..<count] }
    return data
  }
}
