import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// The end each load-row tap of a run report loads, derived again from the frames the list recorded at the tap
  /// (`LoadEnd.at(row:viewport:)`, the function the list decided with), instead of trusting the end the report names.
  /// The strict checker runs it on the home replay report (`spike-rejudge --load-ends`) and requires the two to agree.
  public enum ReportLoadEnds {
    /// One tap's end derived again.
    public struct Derived: Codable, Sendable, Equatable {
      public let seed: UInt64
      public let step: Int
      /// The tap's index in the phase's `loadTaps`.
      public let tap: Int
      public let rowID: String
      public let end: LoadEnd
    }

    /// Every load-row tap of the report, in order. Throws when the report does not decode (a non-finite number, a
    /// tap without its frames).
    public static func derive(_ data: Data) throws -> [Derived] {
      let report = try JSONDecoder().decode(Report.self, from: data)
      return report.seeds.flatMap { seed in
        seed.phases.flatMap { phase in
          (phase.loadTaps ?? []).enumerated().map { index, tap in
            let row = RowFrame(rowID: TimelineRowID(tap.rowID), minY: tap.rowMinY, height: tap.rowHeight)
            let viewport = ProbeViewport(minY: tap.viewportMinY, maxY: tap.viewportMaxY)
            return Derived(
              seed: seed.seed, step: phase.stepIndex, tap: index, rowID: tap.rowID,
              end: LoadEnd.at(row: row, viewport: viewport))
          }
        }
      }
    }

    struct Report: Decodable {
      let seeds: [Seed]
    }

    struct Seed: Decodable {
      let seed: UInt64
      let phases: [Phase]
    }

    struct Phase: Decodable {
      let stepIndex: Int
      let loadTaps: [Tap]?
    }

    /// A tap as the report records it: the row's layout frame and the area between the insets, in layout points.
    struct Tap: Decodable {
      let rowID: String
      let rowMinY: Double
      let rowHeight: Double
      let viewportMinY: Double
      let viewportMaxY: Double
    }
  }
#endif
