import Foundation
import Synchronization

/// Where data came from or went to, as the app tells it apart (docs/spec.md, "Data use").
public enum DataUseSource: Hashable, Sendable {
  case relay(RelayURL)
  /// The pictures of posts and people, those the user uploads among them, and the pages links lead to.
  case pictures
  case videos
  /// The user's preview server, whatever it brings.
  case previewServer
  /// The user's push servers and the bridge to Apple, until a push is on its way: what Apple brings nobody counts.
  case pushServers
  /// What the servers behind NIP-05 and lightning addresses say.
  case addresses
}

/// The network data went through. Whatever is not mobile data counts as Wi-Fi.
public enum DataUseNetwork: Int, Hashable, Sendable {
  case wifi = 0
  case mobile = 1
}

/// What a relay was used for.
public struct RelayPurposes: OptionSet, Hashable, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  /// One of an account's own relays: it reads and writes there.
  public static let own = RelayPurposes(rawValue: 1 << 0)
  /// The posts of other people, and what is sent to them.
  public static let people = RelayPurposes(rawValue: 1 << 1)
  /// Profiles and lists only.
  public static let lookups = RelayPurposes(rawValue: 1 << 2)
  public static let messages = RelayPurposes(rawValue: 1 << 3)
  public static let search = RelayPurposes(rawValue: 1 << 4)
  public static let signer = RelayPurposes(rawValue: 1 << 5)
  public static let wallet = RelayPurposes(rawValue: 1 << 6)
}

/// What was counted of one source on one network. The sizes of a relay's messages are those of their text, or, where the
/// relay compresses them, about what that leaves (`WireSizes`): URLSession says of a WebSocket neither how much it
/// received nor how much it sent.
public struct DataUseCount: Hashable, Sendable {
  public var down: Int64 = 0
  public var up: Int64 = 0
  /// Of a relay: the events it sent, and how many of them the device did not have.
  public var events: Int64 = 0
  public var newEvents: Int64 = 0
  /// Of a relay: the connections that opened, and those that failed or were lost.
  public var connections: Int64 = 0
  public var failures: Int64 = 0
  public var purposes: RelayPurposes = []

  public init() {}

  public var bytes: Int64 { down + up }

  public mutating func add(_ other: DataUseCount) {
    down += other.down
    up += other.up
    events += other.events
    newEvents += other.newEvents
    connections += other.connections
    failures += other.failures
    purposes.formUnion(other.purposes)
  }
}

public struct DataUseKey: Hashable, Sendable {
  public let source: DataUseSource
  public let network: DataUseNetwork

  public init(_ source: DataUseSource, _ network: DataUseNetwork) {
    self.source = source
    self.network = network
  }
}

/// Counts what goes over the network, in memory only: whoever keeps it takes it from time to time (`take()`), so that
/// nothing is written for a message. One for the app, told by whoever loads something, on any thread.
public final class DataUseMeter: Sendable {
  private struct State {
    var network = DataUseNetwork.wifi
    var counts: [DataUseKey: DataUseCount] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  /// The network the phone uses now, for whoever cannot say which one their data took.
  public func setNetwork(_ network: DataUseNetwork) { state.withLock { $0.network = network } }

  /// `network`: the one the data took, where that is known.
  public func count(
    _ source: DataUseSource, on network: DataUseNetwork? = nil, _ change: (inout DataUseCount) -> Void
  ) {
    state.withLock { state in
      change(&state.counts[DataUseKey(source, network ?? state.network), default: DataUseCount()])
    }
  }

  /// What was counted since the last call.
  public func take() -> [DataUseKey: DataUseCount] {
    state.withLock { state in
      defer { state.counts = [:] }
      return state.counts
    }
  }

  /// Puts back what was taken and could not be kept.
  public func giveBack(_ counts: [DataUseKey: DataUseCount]) {
    state.withLock { state in
      for (key, count) in counts { state.counts[key, default: DataUseCount()].add(count) }
    }
  }

  /// For a loader with one purpose.
  public func of(_ source: DataUseSource) -> SourceMeter { SourceMeter(meter: self, source: source) }
}

/// A meter for what loads one kind of thing.
public struct SourceMeter: Sendable {
  let meter: DataUseMeter
  let source: DataUseSource

  public func count(down: Int64, up: Int64 = 0, on network: DataUseNetwork? = nil) {
    guard down > 0 || up > 0 else { return }
    meter.count(source, on: network) {
      $0.down += down
      $0.up += up
    }
  }
}

/// A day of the user's calendar as a number: 20261225.
public struct DataUseDay: Hashable, Comparable, Sendable {
  public let number: Int

  public init(number: Int) {
    self.number = number
  }

  /// The day `date` is in where the phone is.
  public init(_ date: Date, in zone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(number: (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0))
  }

  public static func < (lhs: DataUseDay, rhs: DataUseDay) -> Bool { lhs.number < rhs.number }

  /// The first day of the month that many months before this one's.
  public func startOfMonth(before months: Int = 0) -> DataUseDay {
    let month = number / 10_000 * 12 + number / 100 % 100 - 1 - months
    return DataUseDay(number: (month / 12 * 100 + month % 12 + 1) * 100 + 1)
  }

  /// Noon of it, to show it.
  public func date(in zone: TimeZone = .current) -> Date? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(
      from: DateComponents(year: number / 10_000, month: number / 100 % 100, day: number % 100, hour: 12))
  }
}
