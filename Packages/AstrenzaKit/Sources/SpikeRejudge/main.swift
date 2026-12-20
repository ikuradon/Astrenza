import Foundation
import TimelineSpikeKit

// Judges the drags and flings of timeline probe reports again from their dumped samples and judge input
// (`ReportRejudge`), for the strict candidate checker (scripts/spike-report.py).
//
// Usage: spike-rejudge REPORT.json [REPORT.json ...]
// Prints a JSON array with one verdict per drag and fling phase of every report, in order, each followed by its
// earlier attempts (`attempt`: their index), and exits 0;
// exits 1 when a report cannot be read or decoded (with the reason on standard error).
//
// Usage: spike-rejudge --load-ends REPORT.json [REPORT.json ...]
// Prints a JSON array with the end of every load-row tap of every report, in order, derived again from the frames the
// list recorded at the tap (`ReportLoadEnds`), and exits 0; exits 1 as above.

#if DEBUG
  var arguments = Array(CommandLine.arguments.dropFirst())
  let loadEnds = arguments.first == "--load-ends"
  if loadEnds { arguments.removeFirst() }
  guard !arguments.isEmpty else {
    FileHandle.standardError.write(
      Data("usage: spike-rejudge [--load-ends] REPORT.json [REPORT.json ...]\n".utf8))
    exit(1)
  }
  var verdicts: [ReportRejudge.Verdict] = []
  var ends: [ReportLoadEnds.Derived] = []
  for path in arguments {
    do {
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      if loadEnds {
        ends += try ReportLoadEnds.derive(data)
      } else {
        verdicts += try ReportRejudge.rejudge(data)
      }
    } catch {
      FileHandle.standardError.write(Data("spike-rejudge: \(path): \(error)\n".utf8))
      exit(1)
    }
  }
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  do {
    let output = loadEnds ? try encoder.encode(ends) : try encoder.encode(verdicts)
    FileHandle.standardOutput.write(output + Data("\n".utf8))
  } catch {
    FileHandle.standardError.write(Data("spike-rejudge: \(error)\n".utf8))
    exit(1)
  }
#else
  // The judges are compiled only in debug builds (decision 0002), so a release build has nothing to judge with.
  FileHandle.standardError.write(Data("spike-rejudge: build it in the debug configuration\n".utf8))
  exit(1)
#endif
