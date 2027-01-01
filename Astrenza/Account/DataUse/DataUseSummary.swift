import Foundation
import RelayCore
import Store

/// What the page tells apart, in the order of its bar.
enum DataUsePart: Hashable, CaseIterable {
  case relays
  case pictures
  case videos
  case previewServer
  case pushServers
  case addresses

  init(_ source: DataUseSource) {
    self =
      switch source {
      case .relay: .relays
      case .pictures: .pictures
      case .videos: .videos
      case .previewServer: .previewServer
      case .pushServers: .pushServers
      case .addresses: .addresses
      }
  }

  /// The others are named once there is something.
  fileprivate var isAlwaysNamed: Bool { self == .relays || self == .pictures || self == .videos }
}

/// What was counted in a period, as the page shows it.
struct DataUseSummary {
  /// Bytes, in both directions together.
  struct Amount: Hashable {
    var all: Int64 = 0
    /// Of all.
    var mobile: Int64 = 0
    var wifi: Int64 { all - mobile }

    fileprivate mutating func add(_ count: DataUseCount, on network: DataUseNetwork) {
      all += count.bytes
      if network == .mobile { mobile += count.bytes }
    }
  }

  struct Relay: Identifiable, Hashable {
    let relay: RelayURL
    var count = DataUseCount()
    var amount = Amount()
    /// Of what went through all relays, 0 to 1.
    var share = 0.0
    let since: DataUseDay?
    var id: RelayURL { relay }

    /// How many of its events the device did not have, 0 to 1; nil: it sent none.
    var new: Double? { count.events > 0 ? Double(count.newEvents) / Double(count.events) : nil }
  }

  let period: DataUsePeriod
  private(set) var total = Amount()
  let parts: [(part: DataUsePart, amount: Amount)]
  /// The heaviest first.
  let relays: [Relay]
  /// The first day anything was counted; nil: nothing was.
  let since: DataUseDay?

  init(_ report: DataUseReport, of period: DataUsePeriod) {
    self.period = period
    since = report.since.values.min()
    var parts: [DataUsePart: Amount] = [:]
    var relays: [RelayURL: Relay] = [:]
    for (key, count) in report.counts {
      total.add(count, on: key.network)
      parts[DataUsePart(key.source), default: Amount()].add(count, on: key.network)
      if case .relay(let relay) = key.source {
        relays[relay, default: Relay(relay: relay, since: report.since[key.source])].add(count, on: key.network)
      }
    }
    self.parts = DataUsePart.allCases.map { (part: $0, amount: parts[$0] ?? Amount()) }
      .filter { $0.part.isAlwaysNamed || $0.amount.all > 0 }
    let all = max(1, parts[.relays]?.all ?? 0)
    self.relays = relays.values
      .map { relay in
        var relay = relay
        relay.share = Double(relay.amount.all) / Double(all)
        return relay
      }
      .sorted { ($1.amount.all, $0.relay) < ($0.amount.all, $1.relay) }
  }
}

extension DataUseSummary.Relay {
  fileprivate mutating func add(_ count: DataUseCount, on network: DataUseNetwork) {
    self.count.add(count)
    amount.add(count, on: network)
  }
}
