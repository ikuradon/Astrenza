import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

/// The order of a post's detail (`PostThread`): its parents from the start down, the post, its replies oldest first with
/// the replies to them under them, and a place for what cannot be shown.
struct PostThreadTests {
  static let alice = TestSigner(label: "thread-alice")
  static let bob = TestSigner(label: "thread-bob")

  static func note(_ second: Int64, _ tags: [NostrKit.Tag] = [], by signer: TestSigner = alice) -> Event {
    signer.sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  /// A reply as most clients write it: the start of the conversation and the note answered, marked.
  static func reply(_ second: Int64, to parent: Event, root: Event, by signer: TestSigner = bob) -> Event {
    let tags: [NostrKit.Tag] =
      parent.id == root.id
      ? [["e", root.id.hex, "", "root"]] : [["e", root.id.hex, "", "root"], ["e", parent.id.hex, "", "reply"]]
    return note(second, tags, by: signer)
  }

  static func thread(
    _ opened: Event, _ notes: [Event], deleted: Set<EventID> = [], lookups: [EventID: PostThread.Missing] = [:]
  ) -> PostThread {
    PostThread(
      opened: opened.id, notes: Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) }), deleted: deleted,
      lookups: lookups)
  }

  static func shown(_ entries: [PostThread.Entry]) -> [EventID] { entries.map(\.id) }

  @Test func parentsRunFromTheStartDownAndRepliesFollowWhatTheyAnswerOldestFirst() {
    let root = Self.note(100)
    let middle = Self.reply(200, to: root, root: root)
    let opened = Self.reply(300, to: middle, root: root)
    let first = Self.reply(400, to: opened, root: root)
    let second = Self.reply(500, to: opened, root: root)
    let underFirst = Self.reply(600, to: first, root: root)
    let deeper = Self.reply(700, to: underFirst, root: root)
    let sibling = Self.reply(450, to: middle, root: root)
    let thread = Self.thread(opened, [second, deeper, underFirst, first, sibling, opened, middle, root])
    #expect(Self.shown(thread.parents) == [root.id, middle.id])
    #expect(thread.opened == PostThread.Entry(id: opened.id))
    #expect(Self.shown(thread.replies) == [first.id, underFirst.id, deeper.id, second.id])
    #expect(thread.replies.map(\.depth) == [0, 1, 2, 0])
    #expect(thread.wanted.isEmpty)
  }

  /// The place of a missing parent says so, and the start of the conversation still shows above it.
  @Test func aMissingParentKeepsItsPlaceBetweenTheRootAndThePost() throws {
    let root = Self.note(100)
    let gone = Self.reply(200, to: root, root: root)
    let opened = Self.note(
      300, [["e", root.id.hex, "", "root"], ["e", gone.id.hex, "wss://hint.example.com", "reply"]])
    let loading = Self.thread(opened, [root, opened])
    #expect(Self.shown(loading.parents) == [root.id, gone.id])
    #expect(loading.parents.last?.missing == .loading)
    let hints = try #require(loading.wanted[gone.id])
    #expect(hints.explicit == ["wss://hint.example.com"] && hints.referencing == [opened.id])
    let ended = Self.thread(opened, [root, opened], lookups: [gone.id: .notFound])
    #expect(ended.parents.last?.missing == .notFound)
    // Neither stored: one place, not two, and both are looked for.
    let alone = Self.thread(opened, [opened])
    #expect(Self.shown(alone.parents) == [gone.id])
    #expect(Set(alone.wanted.keys) == [root.id, gone.id])
  }

  /// A reply in this conversation whose own parent is missing is not lost: it shows under the missing parent's place.
  @Test func aReplyToAMissingReplyShowsUnderItsPlace() {
    let opened = Self.note(100)
    let gone = Self.reply(200, to: opened, root: opened)
    let orphan = Self.reply(300, to: gone, root: opened)
    let direct = Self.reply(400, to: opened, root: opened)
    let thread = Self.thread(opened, [opened, orphan, direct])
    #expect(Self.shown(thread.replies) == [gone.id, orphan.id, direct.id])
    #expect(thread.replies.map(\.depth) == [0, 1, 0])
    #expect(thread.replies.first?.missing == .loading)
    #expect(thread.wanted.keys.contains(gone.id))
  }

  /// A quote, with or without a mention marker or an unmarked `e` tag beside it, and a note that mentions the post are
  /// no replies to it, and a quoting note opened has no parent.
  @Test func aQuoteOrAMentionIsNoReply() {
    let opened = Self.note(100)
    let other = Self.note(50)
    let quote = Self.note(200, [["q", opened.id.hex]])
    let oldQuote = Self.note(210, [["e", opened.id.hex, "", "mention"]])
    let bothTags = Self.note(220, [["q", opened.id.hex], ["e", opened.id.hex]])
    let elsewhere = Self.note(230, [["e", other.id.hex, "", "root"], ["e", opened.id.hex, "", "mention"]])
    let thread = Self.thread(opened, [opened, other, quote, oldQuote, bothTags, elsewhere])
    #expect(thread.replies.isEmpty)
    #expect(Self.thread(bothTags, [opened, bothTags]).parents.isEmpty)
  }

  /// A deleted parent, and a deleted reply others answered, keep their places; a deleted reply nobody answered goes.
  @Test func deletedPostsKeepAPlaceOnlyWhereOthersDependOnIt() {
    let root = Self.note(100)
    let opened = Self.reply(200, to: root, root: root)
    let answered = Self.reply(300, to: opened, root: root)
    let answer = Self.reply(400, to: answered, root: root)
    let alone = Self.reply(500, to: opened, root: root)
    let thread = Self.thread(
      opened, [root, opened, answered, answer, alone], deleted: [root.id, answered.id, alone.id])
    #expect(thread.parents.map(\.missing) == [.deleted])
    #expect(Self.shown(thread.replies) == [answered.id, answer.id])
    #expect(thread.replies.map(\.missing) == [.deleted, nil])
  }

  /// Notes that name each other (ids are hashes, so only a broken store or a test has them) end, each shown once.
  @Test func aCycleEndsAndLosesNoReply() throws {
    func event(_ digit: String, _ second: Int64, _ tags: [NostrKit.Tag]) throws -> Event {
      Event(
        id: try Self.id(digit), pubkey: Self.alice.publicKey, createdAt: second, kind: 1, tags: tags, content: digit,
        sig: try #require(Signature(hex: String(repeating: "0", count: 128))))
    }
    let (one, two, three) = (try Self.id("1").hex, try Self.id("2").hex, try Self.id("3").hex)
    let opened = try event("1", 100, [["e", two, "", "reply"]])
    let parent = try event("2", 90, [["e", one, "", "reply"]])
    #expect(Self.shown(Self.thread(opened, [opened, parent]).parents) == [parent.id])
    #expect(Self.thread(opened, [opened, parent]).replies.isEmpty)
    let start = try event("1", 100, [])
    let second = try event("2", 200, [["e", one, "", "root"], ["e", three, "", "reply"]])
    let third = try event("3", 300, [["e", one, "", "root"], ["e", two, "", "reply"]])
    #expect(Self.shown(Self.thread(start, [start, second, third]).replies) == [second.id, third.id])
  }

  private static func id(_ digit: String) throws -> EventID {
    try #require(EventID(hex: String(repeating: digit, count: 64)))
  }

  /// A long exchange stays wide enough to read, in order.
  @Test func deepRepliesAreIndentedNoFurtherThanTheCap() {
    let opened = Self.note(100)
    var notes = [opened]
    for second in 0..<400 { notes.append(Self.reply(200 + Int64(second), to: notes[second], root: opened)) }
    let thread = Self.thread(opened, notes.reversed())
    #expect(Self.shown(thread.replies) == notes.dropFirst().map(\.id))
    #expect(thread.replies.map(\.depth).max() == PostThread.depthCap)
  }
}
