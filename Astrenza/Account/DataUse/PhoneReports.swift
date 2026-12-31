import Foundation
import MetricKit
import Store

/// The report iOS makes of the app once a day (MetricKit): what it measured of the processor and of the network, for the
/// page "Data use". The app sends it nowhere.
enum PhoneReports {
  private static let manager = MetricManager()

  /// Every report from now on, with those of the days the app did not run.
  static func uses() -> AsyncStream<MeasuredUse> {
    let (uses, continuation) = AsyncStream.makeStream(of: MeasuredUse.self)
    let task = Task {
      for await report in manager.metricReports {
        if let use = MeasuredUse(report) { continuation.yield(use) }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return uses
  }
}

extension MeasuredUse {
  /// Nil: the report says nothing of what is shown.
  init?(_ report: MetricReport) {
    // One of its stretches is the whole day, any others are parts of it.
    guard let day = report.intervalEntries.max(by: { $0.duration < $1.duration }) else { return nil }
    self.init(began: report.timeRange.start, ended: report.timeRange.end)
    for value in day.values {
      switch value {
      case .cpuTime(let time): processor = time.value.converted(to: .seconds).value
      case .totalForegroundTime(let time): onScreen = time.value.converted(to: .seconds).value
      case .totalWiFiDownload(let size): wifi = (wifi ?? 0) + Self.bytes(size.value)
      case .totalWiFiUpload(let size): wifi = (wifi ?? 0) + Self.bytes(size.value)
      case .totalCellularDownload(let size): mobile = (mobile ?? 0) + Self.bytes(size.value)
      case .totalCellularUpload(let size): mobile = (mobile ?? 0) + Self.bytes(size.value)
      default: break
      }
    }
    if processor == nil, onScreen == nil, wifi == nil, mobile == nil { return nil }
  }

  private static func bytes(_ size: Measurement<UnitInformationStorage>) -> Int64 {
    Int64(size.converted(to: .bytes).value.rounded())
  }
}
