import AstrenzaCore
import NostrKit

/// Whether an author's NIP-05 address points to their key. It says nothing of who somebody is, and no text of the app
/// says "verified".
public enum NIP05Verdict: Hashable, Sendable {
  /// The address's document names this author.
  case verified
  /// The document was read and does not name this author, or the address is unusable.
  case notVerified
}

/// NIP-05 verdicts by author and address, each until it expires (decision 0002, "Resolvers"): a verified address for
/// `verifiedFor`, a refused one for `notVerifiedFor`. A lookup that failed (no answer, a network error) records no
/// verdict: the scheduler retries it later. Bounded: past `capacity` the verdict that expires first goes.
public struct NIP05Verdicts: Sendable {
  public struct Key: Hashable, Sendable {
    public let author: PublicKey
    /// ASCII and lower-cased (`NIP05Address`), so string equality is byte equality.
    public let address: NIP05Address

    public init(author: PublicKey, address: NIP05Address) {
      self.author = author
      self.address = address
    }
  }

  public let verifiedFor: Interval
  public let notVerifiedFor: Interval
  public let capacity: Int
  private var entries: [Key: (verdict: NIP05Verdict, until: Instant)] = [:]

  public init(verifiedFor: Interval = .hours(24), notVerifiedFor: Interval = .hours(1), capacity: Int = 2000) {
    self.verifiedFor = verifiedFor
    self.notVerifiedFor = notVerifiedFor
    self.capacity = max(1, capacity)
  }

  public var count: Int { entries.count }

  /// The verdict for `key`, while it has not expired.
  public func verdict(_ key: Key, now: Instant) -> NIP05Verdict? {
    guard let entry = entries[key], now < entry.until else { return nil }
    return entry.verdict
  }

  public mutating func record(_ verdict: NIP05Verdict, for key: Key, now: Instant) {
    let until = now + (verdict == .verified ? verifiedFor : notVerifiedFor)
    entries[key] = (verdict, until)
    guard entries.count > capacity else { return }
    entries = entries.filter { now < $0.value.until }
    while entries.count > capacity {
      // The one expiring first, ties by address then key: a fixed order whatever the dictionary's.
      guard let first = entries.min(by: { Self.expiresFirst($0.key, $0.value.until, $1.key, $1.value.until) })
      else { break }
      entries[first.key] = nil
    }
  }

  private static func expiresFirst(_ lhs: Key, _ lhsUntil: Instant, _ rhs: Key, _ rhsUntil: Instant) -> Bool {
    if lhsUntil != rhsUntil { return lhsUntil < rhsUntil }
    if lhs.address != rhs.address { return lhs.address.description < rhs.address.description }
    return lhs.author.hex < rhs.author.hex
  }
}
