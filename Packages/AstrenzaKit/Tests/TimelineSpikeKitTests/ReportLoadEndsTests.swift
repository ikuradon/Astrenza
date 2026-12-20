import Foundation
import Testing

@testable import TimelineSpikeKit

/// The strict checker's load ends (`spike-rejudge --load-ends`): each tap's end derived again from its recorded frames
/// by `LoadEnd.at(row:viewport:)`, whatever end the report names.
struct ReportLoadEndsTests {
  static func report(_ taps: String) -> Data {
    Data(
      """
      {"seeds": [{"seed": 3, "phases": [
        {"stepIndex": 8, "kind": "relaunchRestore"},
        {"stepIndex": 9, "kind": "gapLoad", "loadTaps": [\(taps)]}
      ]}]}
      """.utf8)
  }

  /// A row whose midpoint is above the middle of the area between the insets loads the older end, one at or below it
  /// the newer end; the end the report names is not read.
  @Test func theEndComesFromTheRecordedFramesNotTheReportsLabel() throws {
    let taps = """
      {"rowID": "scan", "end": "newer", "rowMinY": 100, "rowHeight": 52, "viewportMinY": 0, "viewportMaxY": 400},
      {"rowID": "scan", "end": "older", "rowMinY": 174, "rowHeight": 52, "viewportMinY": 0, "viewportMaxY": 400},
      {"rowID": "gap-5", "end": "older", "rowMinY": 300, "rowHeight": 52, "viewportMinY": 0, "viewportMaxY": 400}
      """
    let derived = try ReportLoadEnds.derive(Self.report(taps))
    #expect(derived.map(\.end) == [.older, .newer, .newer])
    #expect(derived.map(\.tap) == [0, 1, 2])
    #expect(derived.allSatisfy { $0.seed == 3 && $0.step == 9 })
    #expect(derived.map(\.rowID) == ["scan", "scan", "gap-5"])
  }

  /// A tap without its frames does not decode: the checker cannot derive its end.
  @Test func aTapWithoutItsFramesIsRefused() {
    #expect(throws: (any Error).self) {
      try ReportLoadEnds.derive(Self.report(#"{"rowID": "scan", "rowMinY": 1, "rowHeight": 2}"#))
    }
  }
}
