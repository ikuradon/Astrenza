import Foundation
import Synchronization
import Testing

@testable import HTTPFetch

/// In the suite of the loads: they share the stub.
extension PublicHTTPSLoaderTests {
  /// What the planet over a picture shows: nothing when the server does not say how large it is, or says it of the
  /// compressed one.
  @Test func aLoadTellsHowMuchIsThereWhenItsLengthIsKnown() async throws {
    let (length, picture) = (["Content-Length": "4800"], Data(count: 4_800))
    StubHTTPS.reset([
      "says.example.com": .body(status: 200, headers: length, picture),
      "says-not.example.com": .body(status: 200, headers: [:], picture),
      "zipped.example.com": .body(
        status: 200, headers: length.merging(["Content-Encoding": "gzip"]) { $1 }, picture),
      "fails.example.com": .body(status: 404, headers: length, picture),
    ])
    let loader = Self.loader()
    for host in ["says", "says-not", "zipped", "fails"] {
      let url = try Self.url("https://\(host).example.com/a")
      let told = Mutex<[Double]>([])
      let hears: LoadProgress.Listener = { part in told.withLock { $0.append(part) } }
      _ = try? await LoadProgress.tell(hears) { () async throws(HTTPSLoadError) in
        try await loader.load(url, accept: "*/*", maximumSize: 4_800)
      }
      let parts = told.withLock { $0 }
      if host == "says" {
        #expect(parts == (1...LoadProgress.steps).map { Double($0) / Double(LoadProgress.steps) })
      } else {
        #expect(parts.isEmpty, "\(host)")
      }
    }
  }
}
