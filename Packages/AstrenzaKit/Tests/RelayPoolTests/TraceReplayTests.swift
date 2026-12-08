import Foundation
import Testing

/// Replays every hand-written trace in `Traces/` (decision 0002: R12, harness rules) against the pool shell on the
/// fake transport, with manual time.
@Suite(.timeLimit(.minutes(1)))
struct TraceReplayTests {
  static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Traces")

  static var traceFiles: [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { $0.hasSuffix(".json") }.sorted()
  }

  @Test func theTracesCoverTheObservedShapes() throws {
    #expect(Self.traceFiles.count >= 6)
  }

  @Test(arguments: traceFiles)
  func replay(_ file: String) async throws {
    let trace = try RelayTrace(json: Data(contentsOf: Self.directory.appendingPathComponent(file)))
    #expect(file == trace.name + ".json", "a trace is named after its file")
    var replayer = TraceReplayer(trace)
    let failures = try await replayer.run()
    #expect(failures.isEmpty, "\(trace.name):\n\(failures.joined(separator: "\n"))")
  }
}
