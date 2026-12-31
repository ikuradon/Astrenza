import Foundation
import RelayCore
import Testing

@testable import Store

/// What was counted stays, by day and network, and goes again (docs/spec.md, "Data use").
struct DataUseLogTests {
  static let relay = DataUseSource.relay(RelayURL("wss://relay-a.example.com"))

  static func noon(_ day: Int) throws -> Date { try #require(DataUseDay(number: day).date()) }

  static func count(_ meter: DataUseMeter, down: Int64, of source: DataUseSource = relay, new: Int64 = 0) {
    meter.count(source) {
      $0.down += down
      $0.events += 10
      $0.newEvents += new
    }
  }

  @Test func daysAddUpToTheMonthAndNetworksStayApart() async throws {
    let meter = DataUseMeter()
    let log = DataUseLog(meter: meter, file: nil)
    Self.count(meter, down: 100, new: 4)
    try await log.write(at: try Self.noon(20_261_130))
    Self.count(meter, down: 20, new: 3)
    meter.count(Self.relay) { $0.purposes = .own }
    try await log.write(at: try Self.noon(20_261_201))
    // Twice on one day, the second time on mobile data.
    Self.count(meter, down: 3, new: 1)
    try await log.write(at: try Self.noon(20_261_225))
    meter.setNetwork(.mobile)
    Self.count(meter, down: 5)
    Self.count(meter, down: 7, of: .videos)
    meter.count(Self.relay) { $0.purposes = .search }

    let today = try await log.report(.today, at: try Self.noon(20_261_225))
    #expect(today.counts[DataUseKey(Self.relay, .wifi)]?.down == 3)
    #expect(today.counts[DataUseKey(Self.relay, .mobile)]?.down == 5)
    #expect(today.counts[DataUseKey(.videos, .mobile)]?.down == 7)
    let month = try await log.report(.month, at: try Self.noon(20_261_225))
    let wifi = try #require(month.counts[DataUseKey(Self.relay, .wifi)])
    #expect(wifi.down == 23)
    #expect(wifi.events == 20)
    #expect(wifi.newEvents == 4)
    #expect(wifi.purposes == .own)
    #expect(month.counts[DataUseKey(Self.relay, .mobile)]?.purposes == .search)
    #expect(month.since[Self.relay] == DataUseDay(number: 20_261_130))
    #expect(month.since[.videos] == DataUseDay(number: 20_261_225))
  }

  @Test func daysOlderThanThirteenMonthsGo() async throws {
    let meter = DataUseMeter()
    let log = DataUseLog(meter: meter, file: nil)
    Self.count(meter, down: 1, of: .pictures)
    try await log.write(at: try Self.noon(20_251_031))
    Self.count(meter, down: 1)
    try await log.write(at: try Self.noon(20_251_101))
    Self.count(meter, down: 1)
    let report = try await log.report(.today, at: try Self.noon(20_261_225))
    #expect(report.since == [Self.relay: DataUseDay(number: 20_251_101)])
  }

  /// What iOS measured stays as it told it, the newest day first, as long as the app's own count, and goes with it.
  @Test func whatTheSystemMeasuredIsKept() async throws {
    let log = DataUseLog(meter: DataUseMeter(), file: nil)
    let now = try Self.noon(20_261_225)
    var days = try [20_251_020, 20_261_223, 20_261_224].map { day in
      let ended = try Self.noon(day)
      return MeasuredUse(began: ended - 86_400, ended: ended)
    }
    days[2].processor = 312.5
    (days[2].onScreen, days[2].wifi) = (5_400, 120_000_000)
    for day in days { try await log.keep(day, at: now) }
    // Told twice, the second time whole.
    days[1].mobile = 7
    try await log.keep(days[1], at: now)
    #expect(try await log.measured() == [days[2], days[1]])
    try await log.reset()
    #expect(try await log.measured().isEmpty)
  }

  /// The file is there after a launch, and nothing of it after a reset.
  @Test func aResetLeavesNothing() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "data-use-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "DataUse.sqlite")
    let now = try Self.noon(20_261_225)
    let meter = DataUseMeter()
    Self.count(meter, down: 9)
    try await DataUseLog(meter: meter, file: file).write(at: now)
    let log = DataUseLog(meter: meter, file: file)
    #expect(try await log.report(.month, at: now).counts[DataUseKey(Self.relay, .wifi)]?.down == 9)
    Self.count(meter, down: 9)
    try await log.reset()
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == [])
    #expect(try await log.report(.month, at: now).counts.isEmpty)
    #expect(try await log.report(.month, at: now).since.isEmpty)
  }

  /// A full disk or a file that cannot be opened loses nothing: it is counted with the next.
  @Test func whatCouldNotBeWrittenIsWrittenLater() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "data-use-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    // A file stands where the folder should be.
    try Data().write(to: folder)
    let now = try Self.noon(20_261_225)
    let meter = DataUseMeter()
    let log = DataUseLog(meter: meter, file: folder.appending(path: "DataUse.sqlite"))
    Self.count(meter, down: 9)
    await #expect(throws: (any Error).self) { try await log.write(at: now) }
    Self.count(meter, down: 1)
    try FileManager.default.removeItem(at: folder)
    #expect(try await log.report(.today, at: now).counts[DataUseKey(Self.relay, .wifi)]?.down == 10)
  }
}
