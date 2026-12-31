import Foundation
import Observation
import RelayCore
import RelayPool
import Store

/// What went over the network, for what and through which relay (docs/spec.md, "Data use"). One for the app: accounts
/// share relays, pictures and this. It brings what the meter counts to the device while the app runs, and reads it for
/// the page.
@MainActor @Observable
final class DataUseModel {
  var period = DataUsePeriod.month
  /// Nil until it was read, and when it cannot be.
  private(set) var summary: DataUseSummary?
  private(set) var isUnreadable = false
  /// What iOS measured itself, the newest day first.
  private(set) var measured: [MeasuredUse] = []
  /// Keeps what iOS tells, from the first time the app is at the front until it ends.
  @ObservationIgnored private var reports: Task<Void, Never>?
  @ObservationIgnored private let log: DataUseLog
  @ObservationIgnored private let backend: any AccountBackend
  /// The time now. Tests set it.
  @ObservationIgnored var now: () -> Date = { .now }
  /// So long at most what was counted is in memory only.
  private static let pace = Duration.seconds(60)

  init(backend: any AccountBackend) {
    self.backend = backend
    log = backend.dataUse
  }

  /// The page opens with this month, whatever it showed when it was left.
  func open() {
    if period != .month { (period, summary) = (.month, nil) }
  }

  /// Writes what was counted at once, and while the app is at the front once a minute until the task is cancelled. The
  /// app going to the background ends the one and starts another, which writes the rest.
  func follow(isActive: Bool) async {
    keepReports()
    await write()
    guard isActive else { return }
    let paths = Task { [meter = log.meter, paths = backend.networkPaths()] in
      for await path in paths where path.available { meter.setNetwork(path.isMobileData ? .mobile : .wifi) }
    }
    defer { paths.cancel() }
    while (try? await Task.sleep(for: Self.pace)) != nil { await write() }
  }

  private func keepReports() {
    guard reports == nil else { return }
    reports = Task { [log, uses = backend.measuredUses(), now] in
      for await use in uses { try? await log.keep(use, at: now()) }
    }
  }

  /// What cannot be written now is written with the next.
  private func write() async { try? await log.write(at: now()) }

  func read() async {
    let period = period
    let report = try? await log.report(period, at: now())
    let measured = (try? await log.measured()) ?? []
    // Another period was picked meanwhile.
    guard !Task.isCancelled, period == self.period else { return }
    (summary, isUnreadable) = (report.map { DataUseSummary($0, of: period) }, report == nil)
    self.measured = measured
  }

  func reset() async {
    try? await log.reset()
    await read()
  }
}

extension DataUseMeter {
  /// The app's one meter: every account's sync, signer and wallet and every loader counts here.
  static let app = DataUseMeter()
}

extension SharedConnectionLedger {
  /// The app's one ledger: every account's sync, signer and wallet asks it before it connects.
  static let app = SharedConnectionLedger()
}

extension RelayPages {
  /// What the relays say of themselves, for every account's sync, signer and wallet.
  static let app = RelayPages(
    URLSessionInformationFetcher(userAgent: RelayPoolConfiguration(seed: 0).userAgent, meter: .app),
    file: .cachesDirectory.appending(path: "Relays/Pages.json", directoryHint: .notDirectory), ledger: .app)
}

extension DataUseLog {
  static let app = DataUseLog(
    meter: .app,
    file: .applicationSupportDirectory.appending(path: "DataUse/DataUse.sqlite", directoryHint: .notDirectory))
}

extension AccountBackend {
  // Backends without network loads (test fakes) count nothing.
  var dataUse: DataUseLog { DataUseLog(meter: DataUseMeter(), file: nil) }
  /// Nor does iOS tell them anything.
  func measuredUses() -> AsyncStream<MeasuredUse> { AsyncStream { $0.finish() } }
}
