import Crypto
import NostrKit

/// Compares the events two sides hold without naming those that both have: the messages of NIP-77 (negentropy, protocol
/// version 1). Both walk the same order, by time and then by id, and tell a fingerprint of each range; a range where the
/// fingerprints differ is split, and a short one is told id by id.
///
/// The other side is a relay, so nothing it says is trusted: every length is checked against the bytes that are left,
/// and no number runs over.
public struct Negentropy: Hashable, Sendable {
  public struct Item: Hashable, Comparable, Sendable {
    public let createdAt: Int64
    public let id: EventID

    public init(createdAt: Int64, id: EventID) { (self.createdAt, self.id) = (createdAt, id) }

    public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.createdAt, lhs.id) < (rhs.createdAt, rhs.id) }
  }

  /// A message that no honest relay sends.
  public struct Nonsense: Error, Hashable {
    public init() {}
  }

  /// What one message of the other side brought.
  public struct Step: Hashable, Sendable {
    /// What to send next. Nil: all is said.
    public internal(set) var reply: [UInt8]?
    /// Held here and not there, and the other way round.
    public internal(set) var lacking: [EventID] = []
    public internal(set) var missing: [EventID] = []
  }

  private struct Entry: Hashable, Sendable {
    let time: UInt64
    let id: [UInt8]
  }

  static let version: UInt8 = 0x61
  static let fingerprintSize = 16
  private static let buckets = 16
  fileprivate enum Mode {
    static let skip: UInt64 = 0
    static let fingerprint: UInt64 = 1
    static let ids: UInt64 = 2
  }

  private let entries: [Entry]
  private let frameLimit: Int

  /// `frameLimit`: no message is longer, in bytes. What does not fit goes on in the next one.
  public init(_ items: some Sequence<Item>, frameLimit: Int = .max) {
    entries = Set(items).filter { $0.createdAt >= 0 }.sorted().map {
      Entry(time: UInt64($0.createdAt), id: $0.id.bytes)
    }
    self.frameLimit = max(4096, frameLimit)
  }

  /// The first message.
  public func opening() -> [UInt8] {
    var writer = Writer()
    split(entries.indices, until: .end, &writer)
    return writer.bytes
  }

  /// Reads a message of the relay's. `isAnswering`: this side did not begin (a relay's part, for the fake one).
  public func answer(_ message: [UInt8], isAnswering: Bool = false) throws(Nonsense) -> Step {
    var reader = Reader(bytes: message[...])
    guard try reader.take(1).first == Self.version else { throw Nonsense() }
    var (writer, step, lower) = (Writer(), Step(), 0)
    while !reader.bytes.isEmpty {
      let bound = try reader.bound()
      let range = lower..<index(of: bound, from: lower)
      let before = writer
      switch try reader.number() {
      case Mode.skip: writer.skip(to: bound)
      case Mode.fingerprint:
        if try Array(reader.take(Self.fingerprintSize)) == fingerprint(range) {
          writer.skip(to: bound)
        } else {
          split(range, until: bound, &writer)
        }
      case Mode.ids:
        let theirs = try reader.ids()
        if isAnswering {
          writeIDs(range, until: bound, &writer)
        } else {
          compare(range, with: theirs, &step)
          writer.skip(to: bound)
        }
      default: throw Nonsense()
      }
      guard writer.bytes.count <= frameLimit - 200 else {
        // This range and all behind it are told as one, and split again in the next message.
        writer = before
        writeFingerprint(lower..<entries.count, until: .end, &writer)
        break
      }
      lower = range.upperBound
    }
    step.reply = writer.bytes.count == 1 && !isAnswering ? nil : writer.bytes
    return step
  }

  // MARK: - Ranges

  /// The first entry that is not below the bound.
  private func index(of bound: Bound, from start: Int) -> Int {
    var (low, high) = (start, entries.count)
    while low < high {
      let middle = (low + high) / 2
      let entry = entries[middle]
      let isBelow =
        entry.time == bound.time ? entry.id.lexicographicallyPrecedes(bound.prefix) : entry.time < bound.time
      if isBelow { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// The ids added up as numbers of 256 bits, little end first, and how many they are, hashed.
  private func fingerprint(_ range: Range<Int>) -> [UInt8] {
    var sum = [UInt8](repeating: 0, count: EventID.byteCount)
    for entry in entries[range] {
      var carry: UInt16 = 0
      for index in sum.indices {
        carry += UInt16(sum[index]) + UInt16(entry.id[index])
        sum[index] = UInt8(truncatingIfNeeded: carry)
        carry >>= 8
      }
    }
    var writer = Writer(bytes: sum)
    writer.number(UInt64(range.count))
    return Array(Crypto.SHA256.hash(data: writer.bytes).prefix(Self.fingerprintSize))
  }

  private func compare(_ range: Range<Int>, with ids: Set<[UInt8]>, _ step: inout Step) {
    var theirs = ids
    let lacking = entries[range].filter { theirs.remove($0.id) == nil }
    step.lacking += lacking.compactMap { EventID(bytes: $0.id) }
    step.missing += theirs.compactMap { EventID(bytes: $0) }.sorted()
  }

  /// A short range is told id by id, a long one as parts with a fingerprint each.
  private func split(_ range: Range<Int>, until end: Bound, _ writer: inout Writer) {
    guard range.count >= Self.buckets * 2 else { return writeIDs(range, until: end, &writer) }
    let (size, extra) = range.count.quotientAndRemainder(dividingBy: Self.buckets)
    var lower = range.lowerBound
    for bucket in 0..<Self.buckets {
      let upper = lower + size + (bucket < extra ? 1 : 0)
      let isLast = upper == range.upperBound
      writeFingerprint(lower..<upper, until: isLast ? end : between(entries[upper - 1], entries[upper]), &writer)
      lower = upper
    }
  }

  private func writeFingerprint(_ range: Range<Int>, until end: Bound, _ writer: inout Writer) {
    writer.range(until: end, Mode.fingerprint)
    writer.bytes += fingerprint(range)
  }

  private func writeIDs(_ range: Range<Int>, until end: Bound, _ writer: inout Writer) {
    writer.range(until: end, Mode.ids)
    writer.number(UInt64(range.count))
    for entry in entries[range] { writer.bytes += entry.id }
  }

  /// The shortest bound that has one below it and not the other.
  private func between(_ last: Entry, _ next: Entry) -> Bound {
    guard last.time == next.time else { return Bound(time: next.time) }
    let shared = zip(last.id, next.id).prefix { $0 == $1 }.count
    return Bound(time: next.time, prefix: next.id.prefix(shared + 1))
  }
}

// MARK: - Bytes

/// Where a range ends: before the first entry of this time whose id is not below the prefix.
private struct Bound: Hashable {
  /// Above every time.
  static let end = Bound(time: .max)
  var time: UInt64
  var prefix: ArraySlice<UInt8> = []
}

/// Numbers are written seven bits a byte, the high ones first; a time as what it is above the one before it, and one
/// more, for nothing is above the end.
private struct Writer {
  var bytes: [UInt8] = [Negentropy.version]
  private var time: UInt64 = 0
  private var skipped: Bound?

  init() {}
  init(bytes: [UInt8]) { self.bytes = bytes }

  mutating func number(_ number: UInt64) {
    var groups = [UInt8(number & 0x7F)]
    var rest = number >> 7
    while rest > 0 {
      groups.append(UInt8(rest & 0x7F) | 0x80)
      rest >>= 7
    }
    bytes += groups.reversed()
  }

  /// What is told of the entries from the last bound to this one.
  mutating func range(until bound: Bound, _ mode: UInt64) {
    if let skipped {
      self.skipped = nil
      range(until: skipped, Negentropy.Mode.skip)
    }
    number(bound.time == .max ? 0 : bound.time - time + 1)
    time = bound.time
    number(UInt64(bound.prefix.count))
    bytes += bound.prefix
    number(mode)
  }

  /// Both sides have the same up to here. It is told only when something follows.
  mutating func skip(to bound: Bound) { skipped = bound }
}

private struct Reader {
  var bytes: ArraySlice<UInt8>
  private var time: UInt64 = 0

  init(bytes: ArraySlice<UInt8>) { self.bytes = bytes }

  mutating func take(_ count: Int) throws(Negentropy.Nonsense) -> ArraySlice<UInt8> {
    guard bytes.count >= count else { throw Negentropy.Nonsense() }
    defer { bytes = bytes.dropFirst(count) }
    return bytes.prefix(count)
  }

  mutating func number() throws(Negentropy.Nonsense) -> UInt64 {
    var number: UInt64 = 0
    while let byte = try take(1).first {
      guard number <= UInt64.max >> 7 else { throw Negentropy.Nonsense() }
      number = number << 7 | UInt64(byte & 0x7F)
      if byte & 0x80 == 0 { break }
    }
    return number
  }

  mutating func bound() throws(Negentropy.Nonsense) -> Bound {
    let above = try number()
    if above == 0 {
      time = .max
    } else {
      let (sum, isOver) = time.addingReportingOverflow(above - 1)
      time = isOver ? .max : sum
    }
    let length = try number()
    guard length <= EventID.byteCount else { throw Negentropy.Nonsense() }
    return Bound(time: time, prefix: try take(Int(length)))
  }

  mutating func ids() throws(Negentropy.Nonsense) -> Set<[UInt8]> {
    let count = try number()
    guard count <= UInt64(bytes.count / EventID.byteCount) else { throw Negentropy.Nonsense() }
    var ids: Set<[UInt8]> = []
    for _ in 0..<count { ids.insert(Array(try take(EventID.byteCount))) }
    return ids
  }
}
