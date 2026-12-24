import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing

@testable import TimelineSources

/// How a post's detail finds the whole conversation (`ConversationWalk`), with the relays and the store it reads.
@MainActor
struct ConversationWalkTests {
  nonisolated static let people = ["ann", "ben", "cat", "dan"].map { TestSigner(label: "walk-" + $0) }

  private func note(_ second: Int64, _ tags: [NostrKit.Tag] = [], by person: Int = 0) -> Event {
    Self.people[person].sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  private func reply(_ second: Int64, to parent: Event, root: Event? = nil, by person: Int = 1) -> Event {
    let start: [NostrKit.Tag] = root.map { [["e", $0.id.hex, "", "root"]] } ?? []
    return note(second, start + [["e", parent.id.hex, "", "reply"]], by: person)
  }

  /// Replies that name only the note they answer are found one after another, to the last.
  @Test func aChainThatNamesOnlyParentsIsFoundToItsEnd() async throws {
    var chain = [note(100)]
    for level in 0..<9 { chain.append(reply(200 + Int64(level), to: chain[level], by: level % 4)) }
    let world = ConversationWorld(opened: chain[0], own: chain)
    try await world.run(.begin)
    #expect(world.shown == chain.dropFirst().map(\.id))
    #expect(world.walk.status == .complete)
  }

  /// More replies than a relay sends in one question, each with an answer that names only its parent: every one is
  /// found, the oldest too, and the questions stay few.
  @Test(arguments: [15, 6]) func aLongConversationIsFoundWhole(page: Int) async throws {
    let start = note(100)
    let direct = (0..<220).map { reply(200 + Int64($0), to: start, root: start, by: $0 % 4) }
    let below = direct.enumerated().map { reply(1_000 + Int64($0.offset), to: $0.element, by: 1) }
    let world = ConversationWorld(opened: start, own: direct + below, cap: page)
    try await world.run(.begin)
    #expect(Set(world.shown) == Set((direct + below).map(\.id)))
    #expect(world.walk.status == .complete)
    #expect(world.questions.count <= 12)
  }

  /// Past the limit it stops and says that there is more; asked for, it goes on to the end.
  @Test func pastTheLimitTheUserAsksForMore() async throws {
    let start = note(100)
    let replies = (0..<130).map { reply(200 + Int64($0), to: start, root: start, by: $0 % 4) }
    let world = ConversationWorld(opened: start, own: replies, cap: 5, posts: 100)
    try await world.run(.begin)
    #expect(world.walk.status == .more)
    #expect(world.shown.count == 100)
    try await world.run(.more)
    #expect(world.shown == replies.map(\.id))
    #expect(world.walk.status == .complete)
  }

  /// A reply is found where the person it answers reads, also when that is neither the account nor who wrote the post.
  @Test func aReplyIsFoundWhereThePersonItAnswersReads() async throws {
    let start = note(100)
    let first = reply(200, to: start, root: start, by: 1)
    let below = reply(300, to: first, root: start, by: 2)
    let world = ConversationWorld(opened: start, own: [first])
    world.inbox(of: Self.people[1], [below])
    try await world.run(.begin)
    #expect(world.shown == [first.id, below.id])
  }

  /// Opened in the middle, a reply whose parent no asked relay has is shown once that is found by its id; so is what
  /// answers the start's other branches left out.
  @Test func aGapInTheMiddleIsLookedForByItsId() async throws {
    let start = note(100)
    let middle = reply(200, to: start, root: start, by: 1)
    let gone = reply(300, to: middle, root: start, by: 2)
    let last = reply(400, to: gone, root: start, by: 3)
    let beside = reply(500, to: start, root: start, by: 3)
    let world = ConversationWorld(opened: middle, own: [last, beside])
    world.elsewhere = [start, gone]
    try await world.run(.begin)
    #expect(world.source.thread?.parents.map(\.id) == [start.id])
    #expect(world.shown == [gone.id, last.id])
    #expect(Set(world.lookups.flatMap(\.self)) == [start.id, gone.id])
  }

  /// A relay the replies are expected on that says nothing is told; one asked on the side is not. Trying again asks for
  /// everything anew.
  @Test func aSilentRelayIsToldAndTryingAgainAsksAgain() async throws {
    let start = note(100)
    let first = reply(200, to: start, root: start, by: 1)
    let quiet = ConversationWorld(opened: start, own: [first])
    quiet.inbox(of: Self.people[1], [], isSilent: true)
    try await quiet.run(.begin)
    #expect(quiet.walk.status == .complete)

    let late = reply(300, to: start, root: start, by: 2)
    let world = ConversationWorld(opened: start, own: [first])
    world.inbox(of: Self.people[0], [late], isSilent: true)
    try await world.run(.begin)
    #expect(world.shown == [first.id] && world.walk.status == .unanswered)
    world.inboxes[Self.people[0].publicKey]?.isSilent = false
    try await world.run(.begin)
    #expect(world.shown == [first.id, late.id] && world.walk.status == .complete)
  }

  /// While the screen is open it asks for what is new, without a word, and for what answers that.
  @Test func newRepliesAreAskedForQuietly() async throws {
    let start = note(100)
    let first = reply(200, to: start, root: start)
    let world = ConversationWorld(opened: start, own: [first])
    try await world.run(.begin)
    let asked = world.questions.count
    let new = reply(900, to: first, by: 2)
    let under = reply(910, to: new, by: 3)
    world.own.events += [new, under]
    try await world.run(.news(since: 800))
    #expect(world.shown == [first.id, new.id, under.id])
    #expect(world.questions[asked].spec.since == 800)
    #expect(world.walk.status == .complete)
  }
}
