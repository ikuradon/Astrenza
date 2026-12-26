import NostrKit
import RelayCore

/// The events a filter matches that one of these relays sent, whoever sent them first.
public struct SentFilter: Hashable, Sendable {
  /// Without the words of a search, which match nothing here (`Filter.matches`).
  public let filter: Filter
  public let relays: Set<RelayURL>
  /// Only what one of the relays sent for this search; nil: whatever it sent them for.
  public let search: TimelineSearch?

  public init(_ filter: Filter, by relays: Set<RelayURL>, for search: TimelineSearch? = nil) {
    var filter = filter
    if search != nil { filter.search = nil }
    (self.filter, self.relays, self.search) = (filter, relays, search)
  }
}

/// A search one of the user's timelines goes on with (docs/spec.md, "Timelines"). Nobody but the relay asked can say what
/// it finds, so the store notes with each event which of them brought it (decision 0005, section 4).
public struct TimelineSearch: Hashable, Sendable {
  /// Whose timeline it is: a relay may answer two readers differently.
  public let account: PublicKey
  /// The words, as they were typed, with all else the relays are asked for.
  public let shape: FilterShape

  /// `nil`: the filter has no words.
  public init?(_ filter: Filter, of account: PublicKey) {
    guard filter.search != nil else { return nil }
    (self.account, shape) = (account, filter.shape)
  }
}
