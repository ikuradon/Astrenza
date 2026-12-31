#if DEBUG
  import Foundation
  import RelayCore
  import Store

  /// Synthetic numbers for the page "Data use" of the fixture accounts: some on the first day of the month, some today.
  enum FixtureDataUse {
    static func log() -> DataUseLog {
      let log = DataUseLog(meter: DataUseMeter(), file: nil)
      Task {
        count(on: log.meter, times: 9)
        let today = Date.now
        try? await log.write(at: DataUseDay(today).startOfMonth().date() ?? today)
        count(on: log.meter, times: 1)
        for use in measured(before: today) { try? await log.keep(use, at: today) }
      }
      return log
    }

    /// The last three days, as if iOS had told of them.
    private static func measured(before now: Date) -> [MeasuredUse] {
      let today = Calendar.current.startOfDay(for: now)
      return (0..<3).map { day in
        let ended = today - Double(day) * 86_400
        var use = MeasuredUse(began: ended - 86_400, ended: ended)
        (use.processor, use.onScreen) = (Double(312 + 97 * day), Double(5_640 - 900 * day))
        (use.wifi, use.mobile) = (Int64(182_000_000 - 31_000_000 * day), Int64(24_500_000 + 6_000_000 * day))
        return use
      }
    }

    /// Ten times this is what the month shows.
    private static let relays: [(key: DataUseKey, count: DataUseCount)] = [
      (relay("relay-a", .wifi), count([1_000, 900], [1_400_000, 90_000], for: [.own, .messages, .lookups])),
      (relay("relay-a", .mobile), count([230, 190], [320_000, 20_000], for: .own)),
      (relay("busy", .wifi), count([4_100, 369], [5_700_000, 60_000], failures: 2, for: .people)),
      (relay("search", .wifi), count([60, 41], [80_000, 4_000], for: .search)),
      (relay("quiet", .wifi), count([0, 0], [300, 2_000], failures: 3, for: .people)),
    ]

    private static func relay(_ name: String, _ network: DataUseNetwork) -> DataUseKey {
      DataUseKey(.relay(RelayURL("wss://\(name).example.com")), network)
    }

    /// `events`: all and new; `bytes`: down and up.
    private static func count(
      _ events: [Int64], _ bytes: [Int64], failures: Int64 = 0, for purposes: RelayPurposes
    ) -> DataUseCount {
      var count = DataUseCount()
      (count.events, count.newEvents) = (events[0], events[1])
      (count.down, count.up) = (bytes[0], bytes[1])
      (count.connections, count.failures, count.purposes) = (4, failures, purposes)
      return count
    }

    private static func count(on meter: DataUseMeter, times: Int64) {
      for _ in 0..<times {
        for (key, count) in relays { meter.count(key.source, on: key.network) { $0.add(count) } }
      }
      meter.of(.pictures).count(down: 4_800_000 * times, up: 210_000 * times, on: .wifi)
      meter.of(.pictures).count(down: 600_000 * times, on: .mobile)
      meter.of(.videos).count(down: 2_400_000 * times, on: .wifi)
      meter.of(.previewServer).count(down: 1_100_000 * times, up: 50_000 * times, on: .mobile)
      meter.of(.addresses).count(down: 30_000 * times, up: 9_000 * times, on: .wifi)
    }
  }
#endif
