import Foundation
import NostrKit

/// Why something typed in cannot be muted.
public enum MuteRefusal: Error, Hashable, Sendable {
  case empty
  case hashtagWithSpaces
  case invalidPattern
  /// The pattern is found in the empty text or in any character, so in every post.
  case matchesEverything
}

extension MuteItem {
  /// The item for something typed in, stored or listed: white space around it and a hashtag's "#" are left out.
  public static func checked(
    _ kind: Kind, _ entry: String, until: Int64? = nil
  ) throws(MuteRefusal) -> MuteItem {
    let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
    let value =
      switch kind {
      case .person: PublicKey(hex: text)?.hex
      case .conversation: EventID(hex: text)?.hex
      // An article's name is its author's, spaces at its end too.
      case .post: PostName(tagValue: entry)?.tagValue
      case .word: MutedWord(text).map { _ in text }
      case .hashtag: try hashtag(text)
      // As it was typed: a space may be part of it.
      case .regex: text.isEmpty ? nil : try MutePattern(entry).source
      }
    guard let value, !value.isEmpty else { throw .empty }
    return MuteItem(kind: kind, value: value, until: until)
  }

  private static func hashtag(_ text: String) throws(MuteRefusal) -> String {
    let name = text.drop { "#＃".contains($0) }
    if name.contains(where: \.isWhitespace) { throw .hashtagWithSpaces }
    return String(name)
  }

  // MARK: - On this device

  private struct Stored: Codable {
    let kind: Kind
    let value: String
    let until: Int64?
    /// Nil: it mutes, as everything an older version kept.
    let state: StoredState?
  }

  private enum StoredState: String, Codable { case paused }

  /// An element that cannot be read leaves the others alone.
  private struct Readable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
  }

  /// The items kept on the device (`storedForm(of:)`), without those that cannot be read.
  public static func items(stored data: Data) -> [MuteItem] {
    let entries = (try? JSONDecoder().decode([Readable<Stored>].self, from: data)) ?? []
    return entries.compactMap(\.value).compactMap { stored in
      var item = try? checked(stored.kind, stored.value, until: stored.until)
      item?.isPaused = stored.state == .paused
      return item
    }
  }

  public static func storedForm(of items: [MuteItem]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(
      items.map { Stored(kind: $0.kind, value: $0.value, until: $0.until, state: $0.isPaused ? .paused : nil) })
  }

  // MARK: - The account's NIP-51 mute list

  /// The kind of the mute list.
  public static let listKind = 10_000

  /// The items of a mute list, each once, without what this app does not know.
  public static func items(listed tags: [Tag]) -> [MuteItem] {
    var seen: Set<MuteItem> = []
    return tags.compactMap { tag in
      let kind: Kind
      switch tag.name {
      case "p": kind = .person
      case "word": kind = .word
      case "t": kind = .hashtag
      case "e": kind = .conversation
      default: return nil
      }
      return tag.value.flatMap { try? checked(kind, $0) }
    }.filter { seen.insert($0).inserted }
  }

  /// The items of the decrypted private part: tags too, as a JSON array.
  public static func items(privatelyListed text: String) -> [MuteItem] {
    let tags = (try? JSONDecoder().decode([Readable<[String]>].self, from: Data(text.utf8))) ?? []
    return items(listed: tags.compactMap(\.value).map { Tag($0) })
  }
}
