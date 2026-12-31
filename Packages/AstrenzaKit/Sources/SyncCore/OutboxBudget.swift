/// How many relays are read (decision 0002, S1; plan 5.2).
public struct OutboxBudget: Hashable, Sendable {
  /// The smaller number of relays, and that of mobile data mode (R7): the user's limit, or what counts where every
  /// further relay costs (`relays(mobileData:savesData:mode:)`).
  public var relays = 20
  public var mobileData = 8
  /// The user limits the relays to these two numbers. Without that as many are read as it takes for everybody to have
  /// two, on any network.
  public var isLimited = false
  /// Where the choice ends by itself, for Home and the timeline in its place together.
  public var most = 60
  /// Relays a resume burst pages at once.
  public var resume = 4
  /// Relays each author is read from, where possible.
  public var redundancy = 2
  /// Sockets the pool may hold in all: the plan's relays, and twelve for questions, posts and profiles.
  public var socketCap = 72

  public init() {}

  /// The relays the plan may read now. The smaller numbers count under the user's limit; in own-relays mode, where each
  /// relay is asked for everybody, so that more relays are more posts; and in Low Data Mode and Low Power
  /// Mode (`savesData`), where the user told the phone to save.
  public func relays(mobileData: Bool, savesData: Bool = false, mode: ReadMode = .outbox) -> Int {
    guard isLimited || savesData || mode == .ownRelays else { return most }
    return min(most, mobileData ? self.mobileData : relays)
  }
}
