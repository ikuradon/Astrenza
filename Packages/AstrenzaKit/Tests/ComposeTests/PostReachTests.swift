import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

/// Whom a post tells (docs/spec.md, "The composer"): what the composer says of it is what goes out.
struct PostReachTests {
  private static let me = TestSigner(label: "reach-me")
  private static let alice = TestSigner(label: "reach-alice")
  private static let bob = TestSigner(label: "reach-bob")
  private static let carol = TestSigner(label: "reach-carol")

  enum Kind: CaseIterable { case alone, reply, quote }

  /// A post of Alice's that tells Bob and the account itself.
  private static let post = alice.sign(
    createdAt: 100, kind: 1, tags: [["p", bob.publicKey.hex], ["p", me.publicKey.hex]], content: "a post")

  /// Names Carol, Alice and the account itself.
  private static func draft() -> PostDraft {
    var draft = PostDraft()
    let names = [(carol, "Carol"), (alice, "Alice"), (me, "Me")].map { signer, name in
      "@" + draft.mention(signer.publicKey, named: name, shortKey: name)
    }
    draft.text = "Hi \(names.joined(separator: ", ")) #One #写真 #one"
    return draft
  }

  private static func event(_ draft: PostDraft, _ kind: Kind) throws -> Event {
    let (account, text) = (me.publicKey, draft.written())
    let event =
      switch kind {
      case .alone: try EventDraft.note(text, notTold: draft.notTold.union([account]), createdAt: 200)
      case .reply: try EventDraft.reply(text, notTold: draft.notTold, to: post, by: account, createdAt: 200)
      case .quote: try EventDraft.quote(text, notTold: draft.notTold, of: post, by: account, createdAt: 200)
      }
    return me.sign(createdAt: event.createdAt, kind: event.kind, tags: event.tags, content: event.content)
  }

  private static func reach(_ draft: PostDraft, _ kind: Kind) -> PostReach {
    let context: PostContext =
      switch kind {
      case .alone: .alone
      case .reply: PostContext(answering: post)
      case .quote: .quotes(alice.publicKey)
      }
    return PostReach(draft.writtenTags, in: context, by: me.publicKey, notTold: draft.notTold)
  }

  private static func values(_ name: String, of event: Event) -> [String?] { event.tags(named: name).map(\.value) }

  /// Without the tick no `p` tag, whether the text names the person or the post it answers does. The name stays a link,
  /// and the reply a reply.
  @Test(arguments: Kind.allCases)
  func whatIsShownIsWhatGoesOut(_ kind: Kind) throws {
    var draft = Self.draft()
    let everybody = Self.reach(draft, kind).people
    let names = [Self.carol, Self.alice].map(\.publicKey)
    #expect(everybody == (kind == .reply ? [Self.alice, Self.carol, Self.bob].map(\.publicKey) : names))
    let all = try Self.event(draft, kind)
    #expect(Self.values("p", of: all) == everybody.map(\.hex))

    draft.notTold = [Self.alice.publicKey]
    let reach = Self.reach(draft, kind)
    let event = try Self.event(draft, kind)
    #expect(reach.people == everybody && reach.told == everybody.filter { $0 != Self.alice.publicKey })
    #expect(Self.values("p", of: event) == reach.told.map(\.hex))
    #expect(reach.hashtags == ["one", "写真"] && Self.values("t", of: event) == reach.hashtags)
    #expect(event.content == all.content && event.tags(named: "e") == all.tags(named: "e"))
    #expect(event.tags(named: "q") == all.tags(named: "q"))
  }

  /// An emoji that was picked and one of the account's own that was typed go out with a picture, each once and in the
  /// order of the text. Any other name stays letters.
  @Test func anEmojiIsThereWhenItGoesOutWithAPicture() throws {
    let (cat, wave) = (
      try #require(CustomEmoji(tag: ["emoji", "cat", "https://media.example.com/cat.png"])),
      try #require(CustomEmoji(tag: ["emoji", "wave", "https://media.example.com/wave.png"]))
    )
    // The account has another one of that name.
    let other = try #require(CustomEmoji(tag: ["emoji", "cat", "https://media.example.com/other.png"]))
    var draft = PostDraft()
    let name = draft.shortcode(for: cat)
    draft.text = ":wave: :\(name): :none: :\(name): 12:30"
    let tags = draft.writtenTags(people: [], own: [other, wave])
    let reach = PostReach(tags, in: .alone, by: Self.me.publicKey, notTold: [])
    #expect(reach.emoji == [wave, cat] && !reach.isEmpty)
    let posted = try EventDraft.note(draft.written(), emoji: draft.emoji + [other, wave], createdAt: 200)
    #expect(posted.tags.compactMap(CustomEmoji.init(tag:)) == reach.emoji)
    let picked = PostReach(draft.writtenTags, in: .alone, by: Self.me.publicKey, notTold: [])
    #expect(picked.emoji == [cat])
  }

  /// Of a long conversation: nobody takes the place of somebody who is not told.
  @Test func aTickTakenAwayCallsNobodyElse() throws {
    let crowd = try (0..<80).map { number in
      try #require(PublicKey(bytes: Array(repeating: 7, count: 31) + [UInt8(number)]))
    }
    let context = PostContext.answers(Self.alice.publicKey, telling: crowd)
    let before = PostReach([], in: context, by: Self.me.publicKey, notTold: [])
    let after = PostReach([], in: context, by: Self.me.publicKey, notTold: [crowd[0]])
    #expect(before.people.count == PostContext.peopleLimit && after.people == before.people)
    #expect(after.told == before.told.filter { $0 != crowd[0] })
  }

  /// Each post of a thread has its own people, and a draft brings them back.
  @Test func theChoiceIsKeptForEachPost() throws {
    var thread = ThreadDraft(Self.draft())
    thread[0].notTold = [Self.alice.publicKey]
    thread.add(after: 0)
    #expect(thread[1].notTold.isEmpty)
    thread[1].notTold = [Self.carol.publicKey]
    #expect(thread[0].notTold == [Self.alice.publicKey])
    #expect(try JSONDecoder().decode(ThreadDraft.self, from: JSONEncoder().encode(thread)) == thread)
  }
}
