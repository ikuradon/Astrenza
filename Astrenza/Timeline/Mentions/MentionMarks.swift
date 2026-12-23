import Foundation
import NostrKit
import Store
import StoreCore
import Synchronization

/// Where an account stands with its mentions, kept on the device.
struct MentionMarks: Codable, Sendable, Equatable {
  /// The newest entry the tab showed: the badge counts those above it.
  var seen: TimelineCursor?
  /// Until when the account's relays were asked for new entries, whole. Not the newest stored one: Home stores the
  /// follows' replies too.
  var checked: Int64?
  /// From when on they were asked, without a stretch left out. What the store holds from before is not all there is.
  var floor: Int64?

  init(seen: TimelineCursor? = nil, checked: Int64? = nil, floor: Int64? = nil) {
    (self.seen, self.checked, self.floor) = (seen, checked, floor)
  }

  private enum CodingKeys: String, CodingKey { case seenAt, seenID, checked, floor }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    if let time = try values.decodeIfPresent(Int64.self, forKey: .seenAt),
      let id = try values.decodeIfPresent(String.self, forKey: .seenID).flatMap(EventID.init(hex:))
    {
      seen = TimelineCursor(createdAt: time, id: id)
    }
    checked = try values.decodeIfPresent(Int64.self, forKey: .checked)
    floor = try values.decodeIfPresent(Int64.self, forKey: .floor)
  }

  func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encodeIfPresent(seen?.createdAt, forKey: .seenAt)
    try values.encodeIfPresent(seen?.id.hex, forKey: .seenID)
    try values.encodeIfPresent(checked, forKey: .checked)
    try values.encodeIfPresent(floor, forKey: .floor)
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

  /// A mark that could not be written is asked, or counted, again at the next launch.
  func save(_ marks: MentionMarks) { try? store.saveMentionMarks(marks, of: account) }
}
