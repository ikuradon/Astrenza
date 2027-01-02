import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import SyncCore

/// The account's own relays (NIP-65) as the user edits them: one entry a relay, with its address as the list writes it.
public enum OwnRelays {
  /// The most relays the app adds up to. A longer list of another app stays as it is.
  public static let limit = 20

  /// Why an address is not added.
  public enum Refusal: Error, Hashable, Sendable {
    case containsPrivateKey
    /// Not the `wss` address of a public host.
    case unusable
    /// An index relay: it holds lists, not posts.
    case index
    case listed
    case tooMany
  }

  /// The relays of a kind 10002, in its order. One it names twice is one entry with both uses; a tag with a use the app
  /// does not know is none, and stays in the list.
  public static func relays(in list: Event?) -> [RelayListEntry] {
    var relays: [RelayListEntry] = []
    for entry in list.map(RelayLists.entries(relayList:)) ?? [] {
      if let index = relays.firstIndex(where: { key($0) == key(entry) }) {
        let first = relays[index]
        relays[index] = RelayListEntry(
          url: first.url, read: first.read || entry.read, write: first.write || entry.write)
      } else {
        relays.append(entry)
      }
    }
    return relays
  }

  /// The entry of a typed address, for reading and writing.
  public static func entry(
    _ address: String, addedTo relays: [RelayListEntry], limit: Int = limit
  ) throws(Refusal) -> RelayListEntry {
    guard !DraftTags.containsPrivateKeyPiece(inAddress: address) else { throw .containsPrivateKey }
    guard let relay = RouteDiscovery.usableRelay(address), relay.string.hasPrefix("wss://") else { throw .unusable }
    guard !BootstrapRelays.isIndex(relay) else { throw .index }
    let entry = RelayListEntry(url: relay.string, read: true, write: true)
    guard !relays.contains(where: { key($0) == key(entry) }) else { throw .listed }
    guard relays.count < limit else { throw .tooMany }
    return entry
  }

  /// Why these relays are not saved: the account could not write anywhere, or nobody could reach it.
  public static func problem(with relays: [RelayListEntry]) -> ComposeRefusal? {
    let usable = relays.filter(isUsable)
    if !usable.contains(where: \.write) { return .noWriteRelay }
    return usable.contains(where: \.read) ? nil : .noReadRelay
  }

  /// The app reads from it and writes to it.
  public static func isUsable(_ entry: RelayListEntry) -> Bool {
    RouteDiscovery.usableRelay(entry.url).map { !BootstrapRelays.isIndex($0) } ?? false
  }

  /// What a relay is told apart by, however its address is written.
  static func key(_ entry: RelayListEntry) -> String { RelayURL(normalizing: entry.url)?.string ?? entry.url }
}

extension EventDraft {
  /// The account's relay list (kind 10002) with the relays the user changed, added and removed: nil when that changes
  /// nothing. `newest`: the newest one, which the new one replaces as a whole, so its other tags, uses the app does not
  /// know and the content stay as they are, also a relay another app changed after `shown`, what the user began with.
  /// Nil for an account that has none yet.
  public static func relayList(
    _ newest: Event?, edited: [RelayListEntry], from shown: [RelayListEntry], createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft? {
    func uses(_ relays: [RelayListEntry]) -> [String: RelayListEntry] {
      Dictionary(relays.map { (OwnRelays.key($0), $0) }) { first, _ in first }
    }
    let (new, old) = (uses(edited), uses(shown))
    func isChanged(_ key: String) -> Bool { new[key]?.read != old[key]?.read || new[key]?.write != old[key]?.write }
    var placed: Set<String> = []
    var tags: [Tag] = []
    for tag in newest?.tags ?? [] {
      guard let entry = RelayLists.entry(tag), case let key = OwnRelays.key(entry), isChanged(key) else {
        tags.append(tag)
        continue
      }
      guard let change = new[key], placed.insert(key).inserted else { continue }
      let all = (newest?.tags ?? []).filter { RelayLists.entry($0).map(OwnRelays.key) == key }
      tags += Self.tags(of: change, instead: all)
    }
    for entry in edited where isChanged(OwnRelays.key(entry)) && placed.insert(OwnRelays.key(entry)).inserted {
      tags += Self.tags(of: entry, instead: [["r", entry.url]])
    }
    guard tags != newest?.tags ?? [] else { return nil }
    if let problem = OwnRelays.problem(with: tags.compactMap(RelayLists.entry)) { throw problem }
    return EventDraft(
      kind: RelayLists.relayListKind, content: newest?.content ?? "", tags: tags,
      createdAt: time(createdAt, after: newest))
  }

  /// The relay's tags with the entry's use in place of theirs. What another app wrote behind the use stays, which takes a
  /// tag for each when both are meant: behind a use stands what stood behind it, or behind the other one if the relay did
  /// not have it yet.
  private static func tags(of entry: RelayListEntry, instead tags: [Tag]) -> [Tag] {
    if entry.read, entry.write, tags.allSatisfy({ $0.fields.count <= 3 }) {
      return [Tag(Array(tags[0].fields.prefix(2)))]
    }
    return [("read", \RelayListEntry.read), ("write", \.write)].filter { entry[keyPath: $0.1] }.map { use, has in
      let own = tags.filter { RelayLists.entry($0)?[keyPath: has] == true }
      let tag = own.first { $0.fields.count > 3 } ?? own.first ?? tags[0]
      return Tag(tag.fields.prefix(2) + [use] + tag.fields.dropFirst(3))
    }
  }
}
