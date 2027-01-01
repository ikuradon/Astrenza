import Foundation
import HomeTimeline
import NostrKit
import Store
import StoreCore
import Synchronization
import TimelineSources

/// What the user chose for Mentions: which entries it lists, and how those about one post stand together.
struct MentionsChoice: Hashable, Sendable {
  var shown = MentionsShown.everything
  var grouping = HomeActivityGrouping.adjacent
}

/// Where an account stands with its mentions, kept on the device. What its relays were asked for is not in it: that is
/// the store's coverage of each relay.
struct MentionMarks: Codable, Sendable, Equatable {
  /// How far the tab showed them: the badge counts what is newer.
  var seen: MentionsSeen?
  var choice = MentionsChoice()

  init(seen: MentionsSeen? = nil, choice: MentionsChoice = MentionsChoice()) {
    (self.seen, self.choice) = (seen, choice)
  }

  /// The first two are all that older versions kept.
  private enum CodingKeys: String, CodingKey { case seenAt, seenID, further, shown, grouping }

  private struct Place: Codable {
    let at: Int64
    let id: String

    init(_ cursor: TimelineCursor) { (at, id) = (cursor.createdAt, cursor.id.hex) }

    var cursor: TimelineCursor? { EventID(hex: id).map { TimelineCursor(createdAt: at, id: $0) } }
  }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    if let time = try values.decodeIfPresent(Int64.self, forKey: .seenAt),
      let id = try values.decodeIfPresent(String.self, forKey: .seenID).flatMap(EventID.init(hex:))
    {
      let further = try values.decodeIfPresent([Int: Place].self, forKey: .further) ?? [:]
      seen = MentionsSeen(TimelineCursor(createdAt: time, id: id), further: further.compactMapValues(\.cursor))
    }
    // One that only a newer version knows is as if nothing was chosen.
    choice.shown = (try? values.decode(MentionsShown.self, forKey: .shown)) ?? .everything
    choice.grouping = (try? values.decode(HomeActivityGrouping.self, forKey: .grouping)) ?? .adjacent
  }

  func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encodeIfPresent(seen?.all.createdAt, forKey: .seenAt)
    try values.encodeIfPresent(seen?.all.id.hex, forKey: .seenID)
    try values.encodeIfPresent(seen?.further.mapValues(Place.init), forKey: .further)
    try values.encode(choice.shown, forKey: .shown)
    try values.encode(choice.grouping, forKey: .grouping)
  }
}

/// Where the marks stay, per account.
protocol MentionMarkStore: Sendable {
  /// `nil`: the account never had any.
  func mentionMarks(of account: PublicKey) throws -> MentionMarks?
  func saveMentionMarks(_ marks: MentionMarks, of account: PublicKey) throws
}

extension GRDBStore: MentionMarkStore {
  private static let mentions = "mentions"

  func mentionMarks(of account: PublicKey) throws -> MentionMarks? {
    try accountSettings(name: Self.mentions, account: account).map {
      try JSONDecoder().decode(MentionMarks.self, from: $0)
    }
  }

  func saveMentionMarks(_ marks: MentionMarks, of account: PublicKey) throws {
    try saveAccountSettings(try JSONEncoder().encode(marks), name: Self.mentions, account: account)
  }
}

/// Marks that end with the app: the tests, and the UI tests' fixture account.
final class MemoryMentionMarks: MentionMarkStore {
  private let marks: Mutex<[PublicKey: MentionMarks]>

  init(_ marks: [PublicKey: MentionMarks] = [:]) { self.marks = Mutex(marks) }

  func mentionMarks(of account: PublicKey) -> MentionMarks? { marks.withLock { $0[account] } }
  func saveMentionMarks(_ marks: MentionMarks, of account: PublicKey) { self.marks.withLock { $0[account] = marks } }
  func removeAll(of account: PublicKey) { marks.withLock { $0[account] = nil } }
}

/// Reads and writes the marks off the main actor, in the order they were handed over.
actor MentionMarkKeeper {
  private let store: any MentionMarkStore
  private let account: PublicKey

  init(store: any MentionMarkStore, account: PublicKey) {
    self.store = store
    self.account = account
  }

  func load() throws -> MentionMarks { try store.mentionMarks(of: account) ?? MentionMarks() }

  /// A mark that could not be written is counted again at the next launch.
  func save(_ marks: MentionMarks) { try? store.saveMentionMarks(marks, of: account) }
}
