import AstrenzaCore
import NostrKit

extension RelayInformation {
  /// The limits of a NIP-11 document.
  public init(document: RelayInformationDocument) {
    self.init(
      maxSubscriptions: document.maxSubscriptions, maxFilters: document.maxFilters, maxLimit: document.maxLimit,
      maxMessageLength: document.maxMessageLength)
  }
}

/// `LearnedLimits` as stored: every time is a wall-clock time (Unix milliseconds), because the monotonic clock's origin
/// does not survive a relaunch (decision 0002, M2b-3 shell line). The shell converts on save and on restore.
public struct PersistedLearnedLimits: Hashable, Sendable {
  public var concurrencyCap: Int?
  public var rateLevel: [String: Int]
  public var refusedShapes: [FilterShape: Int]
  public var classes: Set<RelayClass>
  public var learnedAtUnixMilliseconds: [LearnedLimits.Entry: Int64]

  public init(
    concurrencyCap: Int? = nil, rateLevel: [String: Int] = [:], refusedShapes: [FilterShape: Int] = [:],
    classes: Set<RelayClass> = [], learnedAtUnixMilliseconds: [LearnedLimits.Entry: Int64] = [:]
  ) {
    self.concurrencyCap = concurrencyCap
    self.rateLevel = rateLevel
    self.refusedShapes = refusedShapes
    self.classes = classes
    self.learnedAtUnixMilliseconds = learnedAtUnixMilliseconds
  }

  /// The limits with their monotonic times read as wall-clock times through `mapping`.
  public init(_ learned: LearnedLimits, mapping: WallClockMapping) {
    self.init(
      concurrencyCap: learned.concurrencyCap, rateLevel: learned.rateLevel, refusedShapes: learned.refusedShapes,
      classes: learned.classes, learnedAtUnixMilliseconds: learned.learnedAt.mapValues(mapping.unixMilliseconds(of:)))
  }

  /// The limits on this launch's monotonic clock. A time later than `mapping`'s reading (the wall clock was moved back
  /// since it was saved) counts as learned now, so the entry still expires one lifetime from here instead of never.
  public func restored(mapping: WallClockMapping) -> LearnedLimits {
    var learned = LearnedLimits()
    learned.concurrencyCap = concurrencyCap
    learned.rateLevel = rateLevel
    learned.refusedShapes = refusedShapes
    learned.classes = classes
    learned.learnedAt = learnedAtUnixMilliseconds.mapValues {
      min(mapping.instant(ofUnixMilliseconds: $0), mapping.instant)
    }
    return learned
  }
}

extension RelayURL {
  /// A relay address in the form the pool names relays by: `ws` or `wss` only, scheme and host lower-cased, no
  /// trailing slash on an empty path, no user info, query or fragment. Nil for anything else.
  public init?(normalizing text: String) {
    let trimmed = text.trimmingCharacters(in: " \t\r\n")
    guard let schemeEnd = trimmed.range(of: "://") else { return nil }
    let scheme = trimmed[..<schemeEnd.lowerBound].lowercased()
    guard scheme == "wss" || scheme == "ws" else { return nil }
    let rest = trimmed[schemeEnd.upperBound...]
    guard !rest.contains(where: { $0 == "?" || $0 == "#" || $0 == "@" || $0 == " " }) else { return nil }
    let slash = rest.firstIndex(of: "/") ?? rest.endIndex
    let host = rest[..<slash].lowercased()
    guard !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || ".-:[]".contains($0) }) else { return nil }
    var path = String(rest[slash...])
    while path.hasSuffix("/") { path.removeLast() }
    self.init("\(scheme)://\(host)\(path)")
  }
}

extension String {
  fileprivate func trimmingCharacters(in set: String) -> Substring {
    let characters = Set(set)
    var slice = self[...]
    while let first = slice.first, characters.contains(first) { slice.removeFirst() }
    while let last = slice.last, characters.contains(last) { slice.removeLast() }
    return slice
  }
}

extension Substring {
  fileprivate func range(of needle: String) -> Range<Index>? {
    var index = startIndex
    while index < endIndex {
      if self[index...].hasPrefix(needle) { return index..<self.index(index, offsetBy: needle.count) }
      index = self.index(after: index)
    }
    return nil
  }
}
