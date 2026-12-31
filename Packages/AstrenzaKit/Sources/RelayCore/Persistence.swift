import AstrenzaCore
import NostrKit

extension RelayInformation {
  /// The limits of a NIP-11 document.
  public init(document: RelayInformationDocument) {
    self.init(
      maxSubscriptions: document.maxSubscriptions, maxFilters: document.maxFilters, maxLimit: document.maxLimit,
      maxMessageLength: document.maxMessageLength)
    compares = document.supportedNIPs.contains(77)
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
  /// A relay address in the form the pool, the store and the settings name relays by: `ws` or `wss` only, scheme and
  /// host lower-cased, no user info, query or fragment, no trailing slash on an empty path, and a port of one to five
  /// ASCII digits written without leading zeros and left out when it is the scheme's default (443 for `wss`, 80 for
  /// `ws`), so `wss://host:0443` names the relay `wss://host` names. Two relays that differ only in `ws` and `wss`
  /// stay two: they differ in transport security, and folding them would let a list that names one connect to the
  /// other. Nil for anything else.
  ///
  /// Also nil for an address with a control character (C0, DEL, C1), a line or paragraph separator (U+2028, U+2029)
  /// or a bidi control (U+061C, U+200E, U+200F, U+202A to U+202E, U+2066 to U+2069) anywhere, raw or percent-encoded in
  /// the path: shown in the settings or diagnostics, a bidi control makes one relay's name read as another's, and a
  /// control character or a separator breaks the line it is shown or logged on. Other escapes stay, as relays name paths with them; an escape the check cannot read (a `%` without two
  /// hex digits, or bytes that are not UTF-8) refuses the address, since what it decodes to is unknown.
  public init?(normalizing text: String) {
    let trimmed = text.trimmingCharacters(in: " \t\r\n")
    guard !trimmed.unicodeScalars.contains(where: Self.isRefused) else { return nil }
    guard let schemeEnd = trimmed.range(of: "://") else { return nil }
    let scheme = trimmed[..<schemeEnd.lowerBound].lowercased()
    guard scheme == "wss" || scheme == "ws" else { return nil }
    let rest = trimmed[schemeEnd.upperBound...]
    guard !rest.contains(where: { $0 == "?" || $0 == "#" || $0 == "@" || $0 == " " }) else { return nil }
    let slash = rest.firstIndex(of: "/") ?? rest.endIndex
    let authority = rest[..<slash].lowercased()
    guard !authority.isEmpty, authority.allSatisfy({ $0.isLetter || $0.isNumber || ".-:[]".contains($0) }) else {
      return nil
    }
    var path = rest[slash...]
    while path.hasSuffix("/") { path.removeLast() }
    guard Self.decodesToAllowedText(path) else { return nil }
    self.init("\(scheme)://\(Self.foldingPort(authority, defaultPort: scheme == "wss" ? 443 : 80))\(path)")
  }

  /// The authority with its port written without leading zeros, and without it when it is `defaultPort`. A port that
  /// is not one to five ASCII digits, or an authority that is not a host and one port, stays as written for the route
  /// rule to refuse: folding `host:1:443` to `host:1` would make a refused address usable.
  private static func foldingPort(_ authority: String, defaultPort: Int) -> String {
    guard let colon = authority.lastIndex(of: ":") else { return authority }
    let host = authority[..<colon]
    let port = authority[authority.index(after: colon)...]
    let bracketed = host.hasPrefix("[") && host.hasSuffix("]")
    guard !host.isEmpty, bracketed || !host.contains(where: { ":[]".contains($0) }), (1...5).contains(port.count),
      port.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(port)
    else { return authority }
    return number == defaultPort ? String(host) : "\(host):\(number)"
  }

  /// Whether every escape of `path` is a `%` and two hex digits, the decoded bytes are UTF-8, and the decoded text has
  /// no refused character.
  private static func decodesToAllowedText(_ path: Substring) -> Bool {
    let encoded = Array(path.utf8)
    var decoded: [UInt8] = []
    var index = 0
    while index < encoded.count {
      guard encoded[index] == UInt8(ascii: "%") else {
        decoded.append(encoded[index])
        index += 1
        continue
      }
      guard index + 2 < encoded.count, let high = hexValue(encoded[index + 1]), let low = hexValue(encoded[index + 2])
      else { return false }
      decoded.append(high << 4 | low)
      index += 3
    }
    guard let text = String(validating: decoded, as: UTF8.self) else { return false }
    return !text.unicodeScalars.contains(where: isRefused)
  }

  private static func hexValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    default: nil
    }
  }

  /// A relay address as text to show or speak: every character the rule refuses (control characters, line and
  /// paragraph separators, bidi controls) replaced with U+FFFD. Refusing such an address is not enough once it is
  /// shown: a refusal that repeats it as typed, or a stored list entry the rule now refuses, would reorder or break the
  /// text around it.
  public static func displayForm(of text: String) -> String {
    var shown = String.UnicodeScalarView()
    for scalar in text.unicodeScalars { shown.append(isRefused(scalar) ? "\u{FFFD}" : scalar) }
    return String(shown)
  }

  /// Control characters (C0, DEL, C1), the line and paragraph separators and bidi controls.
  static func isRefused(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true
    default: false
    }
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
