import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What the store holds of a conversation: its notes, and what showing them needs beside them (`HomeStoreReads`).
public struct PostThreadRead: Sendable {
  /// Counts the feed's reads, so an older one never replaces a newer one.
  public let number: Int
  /// The post the detail is of: the post asked for, or the one it reposts.
  public let opened: EventID
  /// The stored events of the conversation, by id: the opened post, its parents and its replies.
  public let notes: [EventID: Event]
  /// The deletions naming them, their authors' profiles and the notes their cards show.
  public let context: [Event]
  /// The muted ones among both.
  public let muted: HomeMuteVerdict
}

/// A post detail's store reads, off the main actor like Home's (`HomeFeed`). Every read reads the whole conversation:
/// it is small, and a second copy kept in step with the store batch by batch would have to know every rule by which a
/// late note connects two others.
public actor PostThreadFeed {
  private let store: any EventStore & Sendable
  private var reads = 0

  /// Posts read upwards, at most. Above them the conversation starts at the oldest one read.
  static let parentLimit = 200
  /// Replies read, at most: more could not be read on a phone, and a post may have tens of thousands.
  static let replyLimit = 1_000

  public init(store: any EventStore & Sendable) {
    self.store = store
  }

  /// The conversation around `id`; around the post it reposts when it is a repost.
  public func read(_ id: EventID, mutes: MuteRules = .none) throws -> PostThreadRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let named = try store.event(id: id)
    let opened = named.flatMap(HomePost.init(event:))?.repostTarget ?? id
    var notes: [EventID: Event] = [:]
    try readParents(of: opened, into: &notes)
    try readReplies(to: opened, into: &notes)
    reads += 1
    let events = notes.values.sorted(by: Event.listedBefore)
    let context = try HomeStoreReads.context(for: events, in: store) { _ in false }
    return PostThreadRead(
      number: reads, opened: opened, notes: notes, context: context, muted: mutes.verdict(on: events + context))
  }

  /// The stored relay lists of `author` (kind 10002 and the older one in kind 3): the relays it reads replies from.
  public func relayLists(of author: PublicKey) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return try store.events(
      matching: Filter(authors: [author], kinds: [RelayLists.relayListKind, RelayLists.contactListKind]))
  }

  /// The post and what it answers, up to the start; a note's root too, in case one between is not stored.
  private func readParents(of opened: EventID, into notes: inout [EventID: Event]) throws {
    var waiting = [opened]
    while let id = waiting.popLast(), notes.count <= Self.parentLimit {
      guard notes[id] == nil, let event = try store.event(id: id) else { continue }
      notes[id] = event
      guard let (root, parent) = PostThread.references(of: event) else { continue }
      waiting += [root?.id, parent.id].compactMap(\.self)
    }
  }

  /// The replies, then the replies to them, and so on: a reply to a reply names the start of the conversation and the
  /// note it answers, which is not the opened post when that one is a reply itself. A stored note they answer that is
  /// no reply here (it only quotes the opened post) is read too: its place would else say it is loading for ever.
  private func readReplies(to opened: EventID, into notes: inout [EventID: Event]) throws {
    var read: Set<EventID> = [opened]
    var asked = [opened]
    while !asked.isEmpty, read.count <= Self.replyLimit {
      let naming = try store.events(
        matching: Filter(kinds: [1], tagValues: ["e": asked.map(\.hex)], limit: Self.replyLimit))
      let replies = naming.filter { event in
        guard notes[event.id] == nil, let (root, parent) = PostThread.references(of: event) else { return false }
        return read.contains(parent.id) || root?.id == opened
      }
      for reply in replies { notes[reply.id] = reply }
      asked = replies.map(\.id)
      read.formUnion(asked)
    }
    for id in read {
      guard let reply = notes[id], let parent = PostThread.references(of: reply)?.parent.id, notes[parent] == nil
      else { continue }
      notes[parent] = try store.event(id: parent)
    }
  }
}
