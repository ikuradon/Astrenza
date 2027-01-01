import Compose
import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

private let alice = TestSigner(label: "draft-alice").publicKey
private let bob = TestSigner(label: "draft-bob").publicKey
private let hanako = TestSigner(label: "draft-hanako").publicKey

private func address(_ key: PublicKey, _ relays: [String] = []) throws -> String {
  try NostrURI.uri(for: .nprofile(ProfilePointer(pubkey: key, relays: relays)))
}

/// The people in a draft (docs/spec.md, "The composer"): `@name` in the text, their address in the post.
struct PostDraftPeopleTests {
  private func draft(_ people: (PublicKey, String?)...) -> PostDraft {
    var draft = PostDraft()
    for (key, name) in people { _ = draft.mention(key, named: name, shortKey: "npub1\(key.hex.prefix(4))") }
    return draft
  }

  @Test func aPickedNameIsPostedAsItsAddress() throws {
    var draft = draft((alice, "Alice Example"), (hanako, "花子"))
    draft.text = "Hi @Alice Example, 今日は@花子さんと。@Alice Example!"
    let relay = RelayURL("wss://relay.example.com")
    let text = draft.written(seenOn: [alice: relay])
    let (first, second) = (try address(alice, [relay.string]), try address(hanako))
    #expect(text == "Hi \(first), 今日は\(second)さんと。\(first)!")
    #expect(draft.mentioned == [alice, hanako])
    // Read back as every app reads it, each is told.
    #expect(try EventDraft.note(text, createdAt: 1).tags.compactMap(\.value) == [alice.hex, hanako.hex])
  }

  /// Nobody is told whom the text does not name: a longer word, an address, a link, a name nobody picked, a taken one.
  @Test(arguments: [
    "@alice", "@ali2", "@ali_", "mail@ali", "https://example.com/@ali", "@Ali", "ali", "@bob", "@@ali", "@ ali",
  ])
  func anotherWordIsNobody(_ text: String) {
    var draft = draft((alice, "ali"))
    draft.text = text
    #expect(draft.written() == text && draft.mentioned.isEmpty)
  }

  @Test func theLongestNameCounts() throws {
    var draft = draft((alice, "Ali"), (bob, "Ali Baba"))
    draft.text = "@Ali Baba @Ali @Ali@Ali Baba"
    let (ali, baba) = (try address(alice), try address(bob))
    // Side by side the two addresses would be one word, which is none.
    #expect(draft.written() == "\(baba) \(ali) \(ali) \(baba)")
  }

  /// Two people of one name are never confused, also when the first is not in the text any more: undoing brings the name
  /// back.
  @Test func aNameStaysItsPersons() throws {
    var draft = draft()
    #expect(draft.mention(alice, named: " Sam\n Example ", shortKey: "npub1aa…1") == "Sam Example")
    #expect(draft.mention(bob, named: "sam example", shortKey: "npub1bb…2") == "sam example (npub1bb…2)")
    #expect(draft.mention(alice, named: "Another name", shortKey: "npub1aa…1") == "Sam Example")
    #expect(draft.mention(hanako, named: " @ ", shortKey: "npub1cc…3") == "npub1cc…3")
    draft.text = "@Sam Example @sam example (npub1bb…2) @npub1cc…3"
    #expect(draft.mentioned == [alice, bob, hanako])
  }

  /// Names begin with the rest of an emoji that was cut off, or an accent: with the "@" that would be one character, and
  /// nobody would be told.
  @Test(arguments: ["\u{FE0F}", "\u{200D}", "\u{1F3FB}", "\u{301}", "\u{FE0F} @\u{301}"])
  func aNameLeavesItsSignAlone(_ rest: String) {
    var draft = PostDraft()
    draft.text = "hi @\(draft.mention(alice, named: rest + "Sam", shortKey: "npub1")) there"
    #expect(draft.text == "hi @Sam there" && draft.mentioned == [alice])
  }

  /// A draft of today's app is a text alone, and one that cannot be read whole still gives its text.
  @Test func aDraftIsReadAsFarAsItCanBe() throws {
    func read(_ json: String) throws -> PostDraft { try JSONDecoder().decode(PostDraft.self, from: Data(json.utf8)) }
    #expect(try read(#"{"text":"half a thought"}"#) == "half a thought")
    #expect(try read(#"{"text":"kept","mentions":[{"name":"x"}],"contentWarning":3}"#) == "kept")
    var draft = draft((alice, "Alice"))
    draft.text = "@Alice"
    draft.contentWarning = ""
    #expect(try JSONDecoder().decode(PostDraft.self, from: JSONEncoder().encode(draft)) == draft)
  }

  /// A post has one picture for each shortcode, and the same picture one shortcode.
  @Test func twoEmojiOfOneNameAreToldApart() throws {
    func emoji(_ name: String, _ file: String) throws -> CustomEmoji {
      try #require(CustomEmoji(tag: ["emoji", name, "https://media.example.com/\(file)"]))
    }
    var draft = PostDraft()
    #expect(draft.shortcode(for: try emoji("cat", "1.png")) == "cat")
    #expect(draft.shortcode(for: try emoji("cat", "2.png")) == "cat_2")
    #expect(draft.shortcode(for: try emoji("cat", "3.png")) == "cat_3")
    #expect(draft.shortcode(for: try emoji("kitten", "1.png")) == "cat")
    #expect(try JSONDecoder().decode(PostDraft.self, from: JSONEncoder().encode(draft)) == draft)
  }

  /// `:@name:` is the picture, which names and tells nobody, and only once it was picked in this draft.
  @Test func aPickedPictureTellsNobody() throws {
    let npub = try NIP19Entity.npub(hanako).bech32()
    let picture = try #require(CustomEmoji(pictureOf: hanako, at: "https://media.example.com/hanako.png"))
    func tags(_ draft: PostDraft) throws -> [NostrKit.Tag] {
      try EventDraft.note(draft.written(), emoji: draft.emoji, createdAt: 1).tags
    }
    var draft = draft((hanako, "花子"))
    draft.text = "cc:@花子: "
    #expect(draft.written() == "cc:\(try address(hanako)): " && draft.facePlaces.isEmpty)

    #expect(draft.picture(picture, of: hanako, named: "花子", shortKey: "npub1") == ":@花子:")
    draft.text = "@花子さん、:@花子:"
    #expect(draft.written() == "\(try address(hanako))さん、:\(npub):")
    #expect(try tags(draft) == [["p", hanako.hex], ["emoji", npub, picture.imageURL]])
    #expect(draft.facePlaces.map { String(draft.text[$0]) } == [":@花子:"])

    draft.text = ":@花子::@花子:"
    #expect(draft.written() == ":\(npub)::\(npub):" && draft.mentioned.isEmpty)
    #expect(try tags(draft) == [["emoji", npub, picture.imageURL]])
    // The colon in the middle is the picture's.
    draft.text = ":@花子:@花子:"
    #expect(draft.written() == ":\(npub):\(try address(hanako)):" && draft.mentioned == [hanako])
  }

  /// Right behind the word "nostr" its colon would make an address of it, and the person would be told.
  @Test(arguments: ["I love nostr", "I love Nostr", "今日もNOSTR"])
  func aPictureAfterTheWordNostrTellsNobody(_ word: String) throws {
    let picture = try #require(CustomEmoji(pictureOf: hanako, at: "https://media.example.com/hanako.png"))
    var draft = PostDraft()
    draft.text = word + draft.picture(picture, of: hanako, named: "花子", shortKey: "npub1") + "!"
    #expect(draft.written() == "\(word) :\(picture.shortcode):!")
    let note = try EventDraft.note(draft.written(), emoji: draft.emoji, createdAt: 1)
    #expect(note.tags == [["emoji", picture.shortcode, picture.imageURL]])
  }

  @Test func theLengthSaysWhatIsLeftOnlyNearTheEnd() {
    #expect(PostDraft("絵文字👨‍👩‍👧").length(withAddresses: 0) == .written(4))
    #expect(PostDraft(String(repeating: "a", count: 16_000)).length(withAddresses: 0) == .left(384))
    #expect(PostDraft(String(repeating: "あ", count: 5_300)).length(withAddresses: 0) == .left(161))
    #expect(PostDraft(String(repeating: "あ", count: 5_300)).length(withAddresses: 4) == .over(106))
    var draft = draft((alice, "a"))
    draft.text = String(repeating: "@a ", count: 300)
    #expect(draft.length(withAddresses: 0) != .written(900), "an address is longer than its name")
  }
}

struct WordBeingWrittenTests {
  /// `|` is the cursor.
  private func word(_ text: String) throws -> WordBeingWritten? {
    let cursor = try #require(text.firstIndex(of: "|"))
    return WordBeingWritten(in: String(text[..<cursor] + text[text.index(after: cursor)...]), at: cursor)
  }

  @Test(arguments: [
    ("@|", ""), ("hi @ali|", "ali"), ("＠花|子", "花"), ("今日は@花|", "花"), ("(@a.b-c|", "a.b-c"), ("@C#de|", "C#de"),
    ("line\n@al|", "al"), ("@me@example.com|", "me@example.com"),
  ])
  func aNameIsWritten(_ text: String, _ typed: String) throws {
    let word = try #require(try word(text))
    #expect(word.kind == .person && word.typed == typed)
  }

  @Test(arguments: [("#|", ""), ("a #nos|", "nos"), ("＃写|", "写"), ("(#a_1|", "a_1")])
  func aHashtagIsWritten(_ text: String, _ typed: String) throws {
    let word = try #require(try word(text))
    #expect(word.kind == .hashtag && word.typed == typed)
  }

  @Test(arguments: [(":ca|", "ca"), ("今日は:cat_1|", "cat_1"), ("：c|", "c"), (":cat::do|", "do")])
  func anEmojiIsWritten(_ text: String, _ typed: String) throws {
    let word = try #require(try word(text))
    #expect(word.kind == .emoji && word.typed == typed)
  }

  /// Not in an address or a link, nor where the app would show no hashtag. A colon alone, a time and an emoji that is
  /// written to its end look for none.
  @Test(arguments: [
    ":|", "note: |", "12:30|", "https|", "https:/|", ":cat:|", "：ね|", "|", "hi |", "@ali |", "@ali\n|", "mail@exam|",
    "https://example.com/@al|", "https://example.com/#to|",
    "写真#タグ|", "#a-b|", "@　|", "|@ali",
  ])
  func noWordIsWritten(_ text: String) throws { #expect(try word(text) == nil) }

  /// On the way from 「は」 to 「はな」 there is 「はn」, which is in no name.
  @Test(arguments: [("@はn|", "は"), ("@はｎ|", "は"), ("@n|", "n"), ("@はな|", "はな"), ("@a.b|", "a.b")])
  func aSyllableWaitsForItsEnd(_ text: String, _ query: String) throws { #expect(try word(text)?.query == query) }

  @Test func aSignIsPutWhereAWordCanBegin() {
    #expect(!WordBeingWritten.needsSpace(for: .person, after: nil))
    #expect(!WordBeingWritten.needsSpace(for: .person, after: "は"))
    #expect(WordBeingWritten.needsSpace(for: .person, after: "a"))
    #expect(WordBeingWritten.needsSpace(for: .hashtag, after: "は"))
    #expect(!WordBeingWritten.needsSpace(for: .hashtag, after: "。"))
  }
}

struct ThreadDraftTests {
  private let alice = TestSigner(label: "thread-draft-alice").publicKey

  /// Alone, too, as beside pictures, which are kept elsewhere: a post must not go out unprotected, or tell somebody, after
  /// it was a draft. What goes on in the next post of the thread is protected as well.
  @Test func whoMaySeeAPostIsKept() throws {
    let hidden = PostDraft(notTold: [alice])
    var thread = ThreadDraft(PostDraft(isProtected: true))
    thread.add(after: 0)
    for thread in [ThreadDraft(hidden), ThreadDraft(PostDraft(isProtected: true)), thread] {
      #expect(!thread.isEmpty)
      #expect(try JSONDecoder().decode(ThreadDraft.self, from: JSONEncoder().encode(thread)) == thread)
    }
    #expect(thread[1].isProtected)
  }

  /// Text is cut out of one post and put into another: its names stay their people's.
  @Test func theNamesOfOnePostAreThoseOfAll() throws {
    var thread = ThreadDraft()
    thread[0].contentWarning = "the end of a story"
    thread.add(after: 0)
    #expect(thread[1].contentWarning == "the end of a story" && thread[1].text.isEmpty)
    #expect(thread[1].mention(alice, named: "Alice", shortKey: "npub1") == "Alice")
    thread[0].text = "hi @Alice"
    #expect(thread[0].mentioned == [alice])
    #expect(try JSONDecoder().decode(ThreadDraft.self, from: JSONEncoder().encode(thread)) == thread)
  }

  /// What is out is not in the draft any more, and the rest answers it.
  @Test func theRestGoesOnFromThePostThatIsOut() throws {
    let id = try #require(EventID(hex: String(repeating: "7", count: 64)))
    var thread: ThreadDraft = "one"
    thread.add(after: 0)
    thread[1].text = "two"
    thread.signed = id
    let rest = thread[1]
    thread.firstIsOut(as: id)
    // From whom it goes out is kept with it.
    thread.account = alice
    #expect(thread.posts == [rest] && thread.after == id && thread.signed == nil && !thread.isEmpty)
    #expect(try JSONDecoder().decode(ThreadDraft.self, from: JSONEncoder().encode(thread)) == thread)
    thread.firstIsOut(as: id)
    #expect(thread == ThreadDraft() && thread.isEmpty)
  }
}
