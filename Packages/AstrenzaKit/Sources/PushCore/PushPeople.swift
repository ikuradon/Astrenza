import Foundation
import NostrKit

/// Many people in little room: their keys as bytes, in order, one after the other. They are looked up as they stand, for
/// the extension that opens a push has hardly any memory (decision 0020, "Memory").
public struct PushPeople: Hashable, Sendable {
  private var keys: [UInt8] = []

  init(_ people: some Collection<PublicKey>) {
    keys.reserveCapacity(people.count * PublicKey.byteCount)
    for person in people.sorted() { keys += person.bytes }
  }

  public var count: Int { keys.count / PublicKey.byteCount }

  /// All of them, unpacked.
  public var all: [PublicKey] { (0..<count).compactMap { PublicKey(bytes: key($0)) } }

  public func contains(_ person: PublicKey) -> Bool {
    let wanted = person.bytes
    var range = 0..<count
    while !range.isEmpty {
      let middle = range.lowerBound + range.count / 2
      if key(middle).lexicographicallyPrecedes(wanted) {
        range = middle + 1..<range.upperBound
      } else {
        range = range.lowerBound..<middle
      }
    }
    return range.lowerBound < count && key(range.lowerBound).elementsEqual(wanted)
  }

  private func key(_ place: Int) -> ArraySlice<UInt8> {
    keys[place * PublicKey.byteCount..<(place + 1) * PublicKey.byteCount]
  }
}

extension PushPeople: Codable {
  public init(from decoder: any Decoder) throws {
    keys = Array(try decoder.singleValueContainer().decode(Data.self))
    guard keys.count.isMultiple(of: PublicKey.byteCount) else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "no list of keys"))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    try value.encode(Data(keys))
  }
}
