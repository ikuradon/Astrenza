import Compose
import HomeTimeline
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

private let me = TestSigner(label: "compose-me")
private let alice = TestSigner(label: "compose-alice")
private let bob = TestSigner(label: "compose-bob")
private let carol = TestSigner(label: "compose-carol")
private let relay = RelayURL("wss://relay.example.com")
private let otherRelay = "wss://other.example.com"
private let now: Int64 = 1_700_000_100

private func note(_ signer: TestSigner, _ content: String = "note", _ tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: 1_700_000_000, kind: 1, tags: tags, content: content)
}

private func signed(_ draft: EventDraft, by signer: TestSigner = me) -> Event {
  signer.sign(createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: draft.content)
}

private func npub(_ signer: TestSigner) -> String { (try? NostrURI.uri(for: .npub(signer.publicKey))) ?? "" }

struct NoteDraftTests {
  @Test func aNoteCarriesTheTagsOfItsText() throws {
    let quoted = note(alice)
    let text = "hi \(npub(bob)) #Nostr nostr:\(try NIP19Entity.note(quoted.id).bech32())\n"
    let draft = try EventDraft.note(text, createdAt: now)
    let tags: [NostrKit.Tag] = [["p", bob.publicKey.hex], ["q", quoted.id.hex], ["t", "nostr"]]
    #expect(draft == EventDraft(kind: 1, content: text, tags: tags, createdAt: now))
  }

  @Test(arguments: ["", " \n\t", "\u{3000}\r\n"])
  func blankTextIsRefused(_ text: String) {
    #expect(throws: ComposeRefusal.empty) { try EventDraft.note(text, createdAt: now) }
    #expect(throws: ComposeRefusal.empty) {
      try EventDraft.reply(text, to: note(alice), by: me.publicKey, createdAt: now)
    }
  }

  /// The NIP-19 example private key, the one the fixture scrub allows.
  @Test func aPrivateKeyInTheTextIsRefused() {
    let text = "my key is nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
    #expect(throws: ComposeRefusal.containsPrivateKey) { try EventDraft.note(text, createdAt: now) }
    #expect(throws: ComposeRefusal.containsPrivateKey) {
      try EventDraft.reply(text, to: note(alice), by: me.publicKey, createdAt: now)
    }
  }

  /// NIP-36. The reason may be left out, and is refused like the text when it holds a key.
  @Test func aContentWarningGoesWithEveryPost() throws {
    let key = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
    let warning: NostrKit.Tag = ["content-warning", "the end of a story"]
    #expect(try EventDraft.note("x", warning: " the end\nof a story", createdAt: now).tags == [warning])
    #expect(try EventDraft.note("x", warning: "", createdAt: now).tags == [["content-warning", ""]])
    let reply = try EventDraft.reply("x", warning: warning.value, to: note(alice), by: me.publicKey, createdAt: now)
    let quote = try EventDraft.quote("x", warning: warning.value, of: note(alice), by: me.publicKey, createdAt: now)
    #expect(signed(reply).contentWarning?.reason == warning.value)
    #expect(signed(quote).contentWarning?.reason == warning.value)
    #expect(throws: ComposeRefusal.containsPrivateKey) { try EventDraft.note("x", warning: key, createdAt: now) }
  }

  /// NIP-30, with the set it is from as in a reaction. What is only written like one stays text.
  @Test func aCustomEmojiBringsItsPicture() throws {
    let tag: NostrKit.Tag = [
      "emoji", "cat", "https://media.example.com/cat.png", "30030:\(alice.publicKey.hex):cats",
    ]
    let cat = try #require(CustomEmoji(tag: tag))
    let dog = try #require(CustomEmoji(tag: ["emoji", "dog", "https://media.example.com/dog.png"]))
    let draft = try EventDraft.note("good :cat: :cat: :bird:", emoji: [cat, dog], createdAt: now)
    #expect(draft.tags == [tag])
    let reply = try EventDraft.reply(":dog:", emoji: [cat, dog], to: note(alice), by: me.publicKey, createdAt: now)
    #expect(signed(reply).customEmoji == [dog])
    #expect(
      try EventDraft.quote(":dog:", emoji: [dog], of: note(alice), by: me.publicKey, createdAt: now).tags.contains(
        dog.tag))
  }

  /// Past what is parsed a mention would tell nobody, silently.
  @Test func aTextLongerThanWhatIsParsedIsRefused() throws {
    let longest = String(repeating: "a", count: 16_384)
    #expect(try EventDraft.note(longest, createdAt: now).tags == [])
    #expect(throws: ComposeRefusal.tooLong) { try EventDraft.note(longest + " \(npub(bob))", createdAt: now) }
  }
}

struct QuoteDraftTests {
  /// Other apps find the quoted post by the address in the text and by the `q` tag; its author is told.
  @Test func aQuoteHoldsTheAddressAndTellsTheAuthor() throws {
    let quoted = note(alice)
    let draft = try EventDraft.quote("look #x", of: quoted, seenOn: relay, by: me.publicKey, createdAt: now)
    let address = NostrURI.address(of: quoted.id, author: alice.publicKey, kind: 1, seenOn: [relay])
    #expect(draft.kind == 1 && draft.content == "look #x\n\(address)")
    #expect(
      draft.tags == [
        ["p", alice.publicKey.hex], ["q", quoted.id.hex, relay.string, alice.publicKey.hex], ["t", "x"],
      ])
    let own = try EventDraft.quote("again", of: note(me), by: me.publicKey, createdAt: now)
    #expect(!own.tags.contains { $0.name == "p" }, "the account told itself")
  }

  /// Without a word of its own it is a repost, which the button beside it does.
  @Test func aQuoteWithoutATextIsRefused() {
    #expect(throws: ComposeRefusal.empty) {
      try EventDraft.quote(" \n", of: note(alice), by: me.publicKey, createdAt: now)
    }
  }
}

struct PictureDraftTests {
  static let hash = String(repeating: "ab", count: 32)

  private func picture(_ name: String, blurhash: String? = nil, alt: String = "") -> UploadedPicture {
    UploadedPicture(
      url: "https://cdn.example.com/\(name)", mediaType: "image/jpeg", sha256: Self.hash, width: 2048, height: 1536,
      blurhash: blurhash, alt: alt)
  }

  private func imeta(_ name: String, _ more: String...) -> NostrKit.Tag {
    Tag(["imeta", "url https://cdn.example.com/\(name)", "m image/jpeg", "x \(Self.hash)", "dim 2048x1536"] + more)
  }

  /// The addresses stand under the text, each described by its `imeta`; the app itself shows the post as pictures only.
  @Test func aPostNamesItsPicturesUnderItsText() throws {
    let blurhash = "LkHm.r$iWWNbXqNbj@so1PWVj@jt"
    let pictures = [picture("1.jpg", blurhash: blurhash, alt: "A hill\nin the rain"), picture("2", alt: " ")]
    let draft = try EventDraft.note("look #x", pictures: pictures, createdAt: now)
    #expect(draft.content == "look #x\nhttps://cdn.example.com/1.jpg\nhttps://cdn.example.com/2")
    #expect(
      draft.tags == [["t", "x"], imeta("1.jpg", "blurhash \(blurhash)", "alt A hill\nin the rain"), imeta("2")])
    let post = try #require(HomePost(event: signed(draft)))
    #expect(post.text == "look #x")
    guard case .media(let shown) = post.body else {
      Issue.record("the pictures are not shown")
      return
    }
    #expect(shown.map(\.alt) == ["A hill\nin the rain", nil])
    #expect(shown.map(\.blurhash?.text) == [blurhash, nil])
    #expect(try EventDraft.note(" \n", pictures: [picture("2")], createdAt: now).content == "https://cdn.example.com/2")
  }

  @Test func aReplyAndAQuoteTakePicturesToo() throws {
    let other = note(alice)
    let reply = try EventDraft.reply("", pictures: [picture("1")], to: other, by: me.publicKey, createdAt: now)
    #expect(reply.content == "https://cdn.example.com/1" && reply.tags.last == imeta("1"))
    #expect(reply.tags.first?.name == "e")
    let quote = try EventDraft.quote("so", pictures: [picture("1")], of: other, by: me.publicKey, createdAt: now)
    let address = NostrURI.address(of: other.id, author: alice.publicKey, kind: 1, seenOn: [])
    #expect(quote.content == "so\nhttps://cdn.example.com/1\n\(address)" && quote.tags.last == imeta("1"))
  }

  @Test func aPrivateKeyInADescriptionIsRefused() {
    let alt = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
    #expect(throws: ComposeRefusal.containsPrivateKey) {
      try EventDraft.note("look", pictures: [picture("1.jpg", alt: alt)], createdAt: now)
    }
  }

  /// One server, one file and a few minutes: whoever gets hold of it can do nothing else with it.
  @Test func anUploadIsAllowedForOneFileOnOneServerOnly() {
    let draft = EventDraft.uploadAuthorization(sha256: Self.hash, host: "Pictures.example.com", now: now)
    #expect(draft.kind == 24_242 && !draft.content.isEmpty && draft.createdAt < now)
    #expect(
      draft.tags == [
        ["t", "upload"], ["x", Self.hash], ["expiration", "\(now + 300)"], ["server", "pictures.example.com"],
      ])
  }
}

struct FollowListDraftTests {
  /// Whatever another app wrote into the list stays: the list is replaced as a whole.
  @Test func oneFollowChangesNothingElseInTheList() throws {
    let others: [NostrKit.Tag] = [
      ["p", alice.publicKey.hex, otherRelay, "Alice"], ["t", "nostr"], ["p", "not a key"], ["p", bob.publicKey.hex],
    ]
    let list = me.sign(createdAt: now + 500, kind: 3, tags: others, content: "{\"\(otherRelay)\":{}}")
    let more = try #require(EventDraft.followList(list, following: carol.publicKey, true, createdAt: now))
    #expect(more.kind == 3 && more.content == list.content && more.tags == others + [["p", carol.publicKey.hex]])
    #expect(more.createdAt == now + 501, "an older list replaces nothing")

    let longer = me.sign(createdAt: now, kind: 3, tags: more.tags + [["p", carol.publicKey.hex, "", "C"]], content: "")
    let less = try #require(EventDraft.followList(longer, following: carol.publicKey, false, createdAt: now + 9))
    #expect(less.tags == others && less.createdAt == now + 9)

    #expect(EventDraft.followList(list, following: alice.publicKey, true, createdAt: now) == nil)
    #expect(EventDraft.followList(list, following: carol.publicKey, false, createdAt: now) == nil)
    #expect(EventDraft.followList(nil, following: carol.publicKey, false, createdAt: now) == nil)
    #expect(
      EventDraft.followList(nil, following: carol.publicKey, true, createdAt: now)?.tags == [
        ["p", carol.publicKey.hex]
      ])
  }
}

struct ReplyDraftTests {
  @Test func aReplyToTheStartNamesItAsTheRootOnly() throws {
    let root = note(alice)
    let draft = try EventDraft.reply("yes", to: root, seenOn: relay, by: me.publicKey, createdAt: now)
    #expect(
      draft.tags == [["e", root.id.hex, relay.string, "root", alice.publicKey.hex], ["p", alice.publicKey.hex]])
    #expect(draft.kind == 1 && draft.content == "yes" && draft.createdAt == now)
  }

  @Test func aReplyToAReplyNamesTheRootAndItsParent() throws {
    let root = note(alice)
    let parent = note(
      bob, "reply",
      [["e", root.id.hex, otherRelay, "root", alice.publicKey.hex], ["p", alice.publicKey.hex], ["t", "x"]])
    let draft = try EventDraft.reply("yes #y", to: parent, by: me.publicKey, createdAt: now)
    #expect(
      draft.tags == [
        ["e", root.id.hex, otherRelay, "root", alice.publicKey.hex],
        ["e", parent.id.hex, "", "reply", bob.publicKey.hex],
        ["p", bob.publicKey.hex], ["p", alice.publicKey.hex], ["t", "y"],
      ])
  }

  /// The old positional tags: the first names the start, the last what the parent answers.
  @Test func theStartIsFoundInPositionalTagsToo() throws {
    let root = note(alice)
    let middle = note(carol, "middle", [["e", root.id.hex]])
    let short = note(bob, "short", [["e", root.id.hex]])
    let long = note(bob, "long", [["e", root.id.hex, "not a relay"], ["e", middle.id.hex]])
    for parent in [short, long] {
      let draft = try EventDraft.reply("yes", to: parent, seenOn: relay, by: me.publicKey, createdAt: now)
      #expect(
        draft.tags.filter { $0.name == "e" } == [
          ["e", root.id.hex, "", "root"], ["e", parent.id.hex, relay.string, "reply", bob.publicKey.hex],
        ])
    }
  }

  /// A quote some clients write with an unmarked `e` tag starts a conversation of its own, as the detail shows it.
  @Test func aQuoteThatNamesItsNoteInAnETagIsTheStart() throws {
    let quoted = note(alice)
    let parent = note(bob, "look", [["e", quoted.id.hex], ["q", quoted.id.hex]])
    let draft = try EventDraft.reply("yes", to: parent, by: me.publicKey, createdAt: now)
    #expect(draft.tags.filter { $0.name == "e" } == [["e", parent.id.hex, "", "root", bob.publicKey.hex]])
  }

  /// What is written is what the post's detail reads: each reply under the one it answers.
  @Test func theDetailShowsRepliesUnderWhatTheyAnswer() throws {
    let root = note(alice)
    let first = signed(try EventDraft.reply("1", to: root, by: bob.publicKey, createdAt: now), by: bob)
    let second = signed(try EventDraft.reply("2", to: first, by: me.publicKey, createdAt: now + 1))
    let third = signed(try EventDraft.reply("3", to: second, by: alice.publicKey, createdAt: now + 2), by: alice)
    let notes = ConversationNotes([root, first, second, third])
    let thread = PostThread(opened: root.id, notes: notes)
    #expect(thread.replies.map(\.id) == [first.id, second.id, third.id])
    #expect(thread.replies.map(\.depth) == [0, 1, 2])
    #expect(PostThread(opened: third.id, notes: notes).parents.map(\.id) == [root.id, first.id, second.id])
  }

  @Test func everyoneIsToldOnceAndTheAccountNever() throws {
    let parent = note(
      alice, "to you",
      [
        ["p", me.publicKey.hex], ["p", bob.publicKey.hex, "x", "junk"], ["p", bob.publicKey.hex], ["p", "no key"],
        ["p", alice.publicKey.hex],
      ])
    let text = "\(npub(carol)) \(npub(alice)) \(npub(me))"
    let draft = try EventDraft.reply(text, to: parent, by: me.publicKey, createdAt: now)
    #expect(
      draft.tags.filter { $0.name == "p" } == [
        ["p", alice.publicKey.hex], ["p", carol.publicKey.hex], ["p", bob.publicKey.hex],
      ])
    let ownPost = try EventDraft.reply("more", to: note(me), by: me.publicKey, createdAt: now)
    #expect(!ownPost.tags.contains { $0.name == "p" })
  }

  @Test func aPostThatNamesHundredsIsNotRepeatedToAll() throws {
    let crowd = try (0..<300).map { number in
      let bytes = Array(repeating: 7, count: 30) + [UInt8(number / 256), UInt8(number % 256)]
      let key = try #require(PublicKey(bytes: bytes))
      return Tag(["p", key.hex])
    }
    let draft = try EventDraft.reply("why", to: note(alice, "hey", crowd), by: me.publicKey, createdAt: now)
    #expect(draft.tags.filter { $0.name == "p" }.count == PostContext.peopleLimit)
  }

  @Test func onlyNotesAreAnswered() {
    let article = alice.sign(createdAt: 1, kind: 30_023, tags: [["d", "a"]], content: "article")
    #expect(throws: ComposeRefusal.unsupportedKind(30_023)) {
      try EventDraft.reply("yes", to: article, by: me.publicKey, createdAt: now)
    }
  }
}

struct ActionDraftTests {
  private let article = alice.sign(createdAt: 1, kind: 30_023, tags: [["d", "a:b"]], content: "article")

  @Test func aReactionNamesThePostItsAuthorAndKind() {
    let post = note(alice)
    let draft = EventDraft.reaction(to: post, seenOn: relay, createdAt: now)
    #expect(
      draft
        == EventDraft(
          kind: 7, content: "+",
          tags: [
            ["e", post.id.hex, relay.string, alice.publicKey.hex], ["p", alice.publicKey.hex], ["k", "1"],
          ], createdAt: now))
    #expect(
      EventDraft.reaction(to: article, createdAt: now).tags.last == ["a", "30023:\(alice.publicKey.hex):a:b"])
  }

  /// A custom emoji goes with the tag that says where its picture is (NIP-30): others read the same reaction.
  @Test func aReactionWithACustomEmojiCarriesItsPicture() throws {
    let tag: NostrKit.Tag = ["emoji", "cat", "https://example.com/cat.png", "30030:\(alice.publicKey.hex):cats"]
    let cat = ReactionEmoji(try #require(CustomEmoji(tag: tag)))
    let post = note(alice)
    let draft = EventDraft.reaction(to: post, with: cat, createdAt: now)
    #expect(draft.content == ":cat:" && draft.tags.last == tag)
    let sent = signed(draft)
    #expect(ReactionEmoji(reaction: sent) == cat && sent.customEmoji.first?.setAddress?.identifier == "cats")
    #expect(HomeActivity.target(of: sent)?.id == post.id)
  }

  @Test func aRepostHoldsTheSignedEventAndNothingARelayAdded() throws {
    let post = note(alice, "line\n\"quoted\" 日本語")
    let received = try Event(json: #"{"seen":"somewhere","# + post.rawJSONString.dropFirst())
    let draft = try EventDraft.repost(of: received, seenOn: relay, createdAt: now)
    #expect(draft.kind == 6)
    #expect(draft.tags == [["e", post.id.hex, relay.string, alice.publicKey.hex], ["p", alice.publicKey.hex]])
    let repost = try #require(Repost(event: signed(draft)))
    let embedded = try #require(try repost.embeddedEvent())
    #expect(repost.target?.id == post.id && repost.targetAuthor == alice.publicKey)
    #expect(embedded.id == post.id && embedded.verify() == .valid)
    #expect(!draft.content.contains("somewhere"))
  }

  @Test func anotherKindIsRepostedAsAGenericRepost() throws {
    let draft = try EventDraft.repost(of: article, seenOn: relay, createdAt: now)
    #expect(draft.kind == 16)
    #expect(
      draft.tags.suffix(2) == [["k", "30023"], ["a", "30023:\(alice.publicKey.hex):a:b", relay.string]])
  }

  @Test func aProtectedPostIsNotReposted() {
    #expect(throws: ComposeRefusal.protected) {
      try EventDraft.repost(of: note(alice, "for you", [["-"]]), createdAt: now)
    }
  }

  /// NIP-40: whoever hands it on would show it after its author wanted it gone.
  @Test func aPostPastItsEndIsNeitherRepostedNorQuoted() throws {
    let (open, ended) = (note(alice, "", [["expiration", "\(now + 1)"]]), note(alice, "", [["expiration", "\(now)"]]))
    _ = try EventDraft.repost(of: open, createdAt: now)
    _ = try EventDraft.quote("look", of: open, by: me.publicKey, createdAt: now)
    #expect(throws: ComposeRefusal.ended) { try EventDraft.repost(of: ended, createdAt: now) }
    #expect(throws: ComposeRefusal.ended) {
      try EventDraft.quote("look", of: ended, by: me.publicKey, createdAt: now)
    }
  }

  @Test func aDeletionNamesItsEventsAndTheirKinds() throws {
    let post = note(me)
    let likes = [1, 2].map { me.sign(createdAt: $0, kind: 7, content: "+") }
    let own = me.sign(createdAt: 1, kind: 30_023, tags: [["d", "x"]], content: "article")
    let draft = try EventDraft.deletion(of: [post] + likes + [own], by: me.publicKey, createdAt: now)
    #expect(draft.kind == 5 && draft.content.isEmpty)
    #expect(
      draft.tags
        == ([post] + likes + [own]).map { ["e", $0.id.hex] } + [
          ["a", "30023:\(me.publicKey.hex):x"], ["k", "1"], ["k", "7"], ["k", "30023"],
        ])
  }

  /// A deletion goes where the event went: to the relays of the people it was for.
  @Test func aDeletionTellsThePeopleTheEventWasFor() throws {
    let people = [["p", alice.publicKey.hex], ["p", me.publicKey.hex], ["p", alice.publicKey.hex, relay.string]]
    let reply = me.sign(createdAt: 1, kind: 1, tags: people.map(Tag.init), content: "a reply")
    let draft = try EventDraft.deletion(of: [reply], by: me.publicKey, createdAt: now)
    #expect(draft.tags.filter { $0.name == "p" } == [["p", alice.publicKey.hex]])
  }

  @Test func onlyOwnEventsAreDeleted() {
    #expect(throws: ComposeRefusal.notOwnEvent) {
      try EventDraft.deletion(of: [note(me), note(alice)], by: me.publicKey, createdAt: now)
    }
    #expect(throws: ComposeRefusal.empty) { try EventDraft.deletion(of: [], by: me.publicKey, createdAt: now) }
  }
}

struct PostAddressTests {
  @Test func theAddressSaysWhereThePostIs() throws {
    let post = note(alice)
    let tooLong = RelayURL("wss://relay.example.com/" + String(repeating: "a", count: 300))
    let relays = [tooLong] + (1...4).map { RelayURL("wss://relay.example.com/\($0)") }
    let address = NostrURI.address(of: post.id, author: alice.publicKey, kind: 1, seenOn: relays)
    let pointer = EventPointer(
      id: post.id, relays: ["wss://relay.example.com/1", "wss://relay.example.com/2", "wss://relay.example.com/3"],
      author: alice.publicKey, kind: 1)
    #expect(try NostrURI.entity(from: address) == .nevent(pointer))
    #expect(try NostrURI.entity(from: NostrURI.address(of: post.id)) == .note(post.id))
  }
}
