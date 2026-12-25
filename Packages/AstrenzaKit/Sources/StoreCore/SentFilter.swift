import NostrKit
import RelayCore

/// The events a filter matches that one of these relays sent, whoever sent them first.
public struct SentFilter: Hashable, Sendable {
  public let filter: Filter
  public let relays: Set<RelayURL>

  public init(_ filter: Filter, by relays: Set<RelayURL>) {
    (self.filter, self.relays) = (filter, relays)
  }
}
