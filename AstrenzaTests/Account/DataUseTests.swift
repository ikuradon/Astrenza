import Foundation
import MetricKit
import RelayCore
import RelayPool
import Store
import Testing

@testable import Astrenza

/// What "Data use" makes of what was counted (docs/spec.md, "Data use").
@MainActor
@Suite(.hangCap)
struct DataUseTests {
  static func relay(_ name: String) -> DataUseSource { .relay(RelayURL("wss://\(name).example.com")) }

  static func count(
    _ meter: DataUseMeter, _ source: DataUseSource, down: Int64, up: Int64 = 0, events: Int64 = 0, new: Int64 = 0,
    on network: DataUseNetwork = .wifi
  ) {
    meter.count(source, on: network) {
      $0.down += down
      $0.up += up
      $0.events += events
      $0.newEvents += new
    }
  }

  @Test func theHeaviestRelayComesFirstWithItsPartOfAll() async throws {
    let backend = FakeBackend()
    let model = DataUseModel(backend: backend)
    let meter = backend.dataUse.meter
    Self.count(meter, Self.relay("light"), down: 200, events: 10, new: 9)
    Self.count(meter, Self.relay("busy"), down: 500, up: 100, events: 90, new: 9)
    Self.count(meter, Self.relay("busy"), down: 200, events: 10, on: .mobile)
    Self.count(meter, .pictures, down: 1_000, on: .mobile)
    await model.read()
    let summary = try #require(model.summary)
    #expect(summary.relays.map(\.relay.string) == ["wss://busy.example.com", "wss://light.example.com"])
    #expect(summary.relays.map(\.share) == [0.8, 0.2])
    #expect(summary.relays.map(\.new) == [0.09, 0.9])
    #expect(summary.relays.map(\.amount.mobile) == [200, 0])
    #expect([summary.total.all, summary.total.wifi, summary.total.mobile] == [2_000, 800, 1_200])
    // Nobody asked a preview server or an address.
    #expect(summary.parts.map(\.part) == [.relays, .pictures, .videos])
    #expect(summary.parts.map(\.amount.all) == [1_000, 1_000, 0])
    #expect(summary.since == DataUseDay(.now))
  }

  /// The app goes to the background: what is in memory is written, and the network of now counts from the first path on.
  @Test func leavingTheAppKeepsWhatWasCounted() async throws {
    let backend = FakeBackend()
    let model = DataUseModel(backend: backend)
    let run = Task { await model.follow(isActive: true) }
    Self.count(backend.dataUse.meter, Self.relay("busy"), down: 1)
    run.cancel()
    await run.value
    await model.follow(isActive: false)
    #expect(backend.dataUse.meter.take().isEmpty)
    await model.read()
    #expect(model.summary?.total.all == 1)
  }

  /// The numbers of another day are not shown as this month's meanwhile.
  @Test func thePageOpensWithThisMonth() async {
    let model = DataUseModel(backend: FakeBackend())
    model.period = .today
    await model.read()
    #expect(model.summary != nil)
    model.open()
    #expect(model.period == .month && model.summary == nil)
    await model.read()
    model.open()
    #expect(model.summary != nil)
  }

  /// A made-up report of iOS, as it writes them down: a whole day and an hour of it, and no word of mobile data.
  static let report = """
    {"stateEntries": [], "timeRange": {"begin": 800000000, "end": 800086400}, "intervalEntries": [
      {"states": [], "duration": {"value": 1, "unit": "hr"}, "values": [
        {"cpuTimeMetric": {"value": {"value": 9, "unit": "s"}}}]},
      {"states": [], "duration": {"value": 24, "unit": "hr"}, "values": [
        {"cpuTimeMetric": {"value": {"value": 312, "unit": "s"}}},
        {"totalForegroundTimeMetric": {"value": {"value": 94, "unit": "min"}}},
        {"totalWiFiDownloadMetric": {"value": {"value": 120, "unit": "MB"}}},
        {"totalWiFiUploadMetric": {"value": {"value": 500, "unit": "kB"}}}]}]}
    """

  /// What iOS told is kept and shown, and what it did not say is not shown as nothing. A reset forgets it with the rest.
  @Test func whatIOSMeasuredIsKept() async throws {
    let use = try #require(MeasuredUse(JSONDecoder().decode(MetricReport.self, from: Data(Self.report.utf8))))
    #expect(use.ended.timeIntervalSince(use.began) == 86_400)
    #expect([use.processor, use.onScreen] == [312, 5_640])
    #expect([use.wifi, use.mobile] == [120_500_000, nil])
    let backend = FakeBackend()
    let model = DataUseModel(backend: backend)
    model.now = { use.ended }
    await model.follow(isActive: false)
    backend.phoneReports.continuation.yield(use)
    await eventually {
      await model.read()
      return model.measured == [use]
    }
    await model.reset()
    #expect(model.measured.isEmpty)
  }

  /// What was counted names relays: nothing of it stays when no account does.
  @Test func removingTheLastAccountForgetsTheRelays() async throws {
    let backend = FakeBackend()
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    Self.count(backend.dataUse.meter, Self.relay("busy"), down: 1)
    await app.dataUse.read()
    #expect(app.dataUse.summary?.relays.count == 1)
    await app.remove(FixtureData.account)
    #expect(app.tabs == nil)
    #expect(app.dataUse.summary?.relays.isEmpty == true)
    #expect(app.dataUse.summary?.since == nil)
  }
}
