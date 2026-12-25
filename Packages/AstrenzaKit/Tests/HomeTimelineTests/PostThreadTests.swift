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
    PostThread(opened: opened.id, notes: ConversationNotes(notes), deleted: deleted, lookups: lookups)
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
    #expect(thread.opened.missing == nil && thread.opened.answers?.id == middle.id)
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
    #expect(alone.wantedInOrder == [gone.id, root.id])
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

  // MARK: Gaps below a post in the middle

  /// Opened in the middle, a reply to a post that is not stored names only the start. Where it names the opened post
  /// between the two, it is below it: the missing post has a place. Where it does not, the missing post is looked for,
  /// and shows with what answers it once it leads here.
  @Test func aMissingReplyBelowAPostInTheMiddleIsLookedForAndHasAPlaceWhereItIsKnownToBeHere() {
    let root = Self.note(100)
    let opened = Self.reply(200, to: root, root: root)
    let gone = Self.reply(300, to: opened, root: root)
    let silent = Self.reply(400, to: gone, root: root)
    let unknown = Self.thread(opened, [root, opened, silent])
    #expect(unknown.replies.isEmpty)
    #expect(unknown.wantedInOrder == [gone.id])
    #expect(Self.shown(Self.thread(opened, [root, opened, gone, silent]).replies) == [gone.id, silent.id])

    let positional = Self.note(500, [["e", root.id.hex], ["e", opened.id.hex], ["e", gone.id.hex]], by: Self.bob)
    let known = Self.thread(opened, [root, opened, silent, positional])
    #expect(Self.shown(known.replies) == [gone.id, silent.id, positional.id])
    #expect(known.replies.map(\.depth) == [0, 1, 1])
    // One that quotes the opened post in another branch does not place it here.
    let quoting = Self.note(
      600, [["e", root.id.hex], ["e", opened.id.hex], ["e", gone.id.hex], ["q", opened.id.hex]], by: Self.bob)
    #expect(Self.thread(opened, [root, opened, quoting]).replies.isEmpty)
  }

  /// Other branches of the conversation are not listed, whether or not they are complete.
  @Test func anotherBranchIsNotListed() {
    let root = Self.note(100)
    let opened = Self.reply(200, to: root, root: root)
    let sibling = Self.reply(300, to: root, root: root)
    let under = Self.reply(400, to: sibling, root: root)
    let thread = Self.thread(opened, [root, opened, sibling, under])
    #expect(thread.replies.isEmpty && thread.wanted.isEmpty)
  }

  // MARK: Whom a reply answers

  /// The lines lead from each reply to its answers, and end at the last one. A reply says whom it answers where the row
  /// above it is another one.
  @Test func linesLeadToEveryAnswerAndARowSaysWhomWhereTheRowAboveIsAnotherOne() {
    let opened = Self.note(100)
    let first = Self.reply(200, to: opened, root: opened)
    let below = Self.reply(300, to: first, root: opened, by: Self.alice)
    let deeper = Self.reply(400, to: below, root: opened)
    let second = Self.reply(500, to: first, root: opened)
    let other = Self.reply(600, to: opened, root: opened)
    let replies = Self.thread(opened, [opened, first, below, deeper, second, other]).replies
    #expect(Self.shown(replies) == [first.id, below.id, deeper.id, second.id, other.id])
    #expect(replies.map(\.saysWhom) == [false, false, false, true, false])
    #expect(replies[3].answers == PostThread.Answered(id: first.id, author: Self.bob.publicKey))
    #expect(replies.map(\.lines.hangs) == [true, true, false, false, false])
    #expect(
      replies.map(\.lines.top) == [
        .none, .branch(continues: true), .branch(continues: false), .branch(continues: false), .none,
      ])
    #expect(replies.map(\.lines.passing) == [[], [], [0], [], []])
    #expect(replies.map(\.endsBranch) == [false, false, false, true, true])
  }

  /// Past the last level the picture of a reply stands under that of the one it answers: a line joins them when they
  /// follow each other, and the second answer to one of them says whom it answers.
  @Test func pastTheLastLevelALineJoinsOnlyWhatFollowsWhatItAnswers() {
    let opened = Self.note(100)
    var chain = [opened]
    for level in 0..<7 { chain.append(Self.reply(200 + Int64(level), to: chain[level], root: opened)) }
    let second = Self.reply(900, to: chain[5], root: opened, by: Self.alice)
    let replies = Self.thread(opened, chain + [second]).replies
    #expect(Self.shown(replies) == chain.dropFirst().map(\.id) + [second.id])
    #expect(replies.map(\.depth) == [0, 1, 2, 3, 4, 4, 4, 4])
    #expect(replies.map(\.saysWhom) == [false, false, false, false, false, false, false, true])
    #expect(replies[5].lines.top == .straight && replies[6].lines.top == .straight)
    #expect(replies[7].lines.top == .none && replies[7].answers?.id == chain[5].id)
    #expect(replies.map(\.lines.hangs) == [true, true, true, true, true, true, false, false])
  }

  /// A reply that names the opened post as the start and answers a post elsewhere is listed, and says whom it answers.
  @Test func aReplyWhoseTagsLeadElsewhereSaysWhomItAnswers() {
    let opened = Self.note(100)
    let elsewhere = Self.note(50, by: Self.bob)
    let odd = Self.reply(200, to: elsewhere, root: opened, by: Self.alice)
    let under = Self.reply(150, to: odd, root: opened)
    let replies = Self.thread(opened, [opened, elsewhere, odd, under]).replies
    #expect(Self.shown(replies) == [odd.id, under.id])
    #expect(replies.map(\.saysWhom) == [true, false])
    #expect(replies[0].answers?.author == Self.bob.publicKey)
  }

  /// A long conversation is listed from its top, and says that it goes on.
  @Test func aLongConversationIsCutAtItsEnd() {
    let opened = Self.note(100)
    let replies = (0..<30).map { Self.reply(200 + Int64($0), to: opened, root: opened) }
    let notes = ConversationNotes(replies + [opened])
    let cut = PostThread(opened: opened.id, notes: notes, limit: 20)
    #expect(cut.isCut && Self.shown(cut.replies) == replies.prefix(20).map(\.id))
    #expect(!PostThread(opened: opened.id, notes: notes, limit: 30).isCut)
  }
}
