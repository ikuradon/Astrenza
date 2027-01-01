import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "text-run-alice")
private let bob = TestSigner(label: "text-run-bob")
private let carol = TestSigner(label: "text-run-carol")

private func note(_ signer: TestSigner, _ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
  signer.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

private func profile(_ signer: TestSigner, _ second: Int64, _ name: String) -> Event {
  signer.sign(createdAt: second, kind: 0, content: #"{"name":"\#(name)"}"#)
}

private func uri(_ entity: NIP19Entity) throws -> String { try NostrURI.uri(for: entity) }

private func everything(_: String) -> Bool { true }

/// What a row draws of a note's text (docs/spec.md, "A post in a list").
struct HomeTextRunTests {
  /// No `p`, `q` or `t` tag is needed for any of them.
  @Test func aNotesTextIsSplitIntoWhatATapOpens() throws {
    let quoted = note(bob, 1, "quoted")
    let other = note(bob, 2, "other")
    let content = """
      hi \(try uri(.npub(bob.publicKey))) and \(try uri(.nprofile(ProfilePointer(pubkey: carol.publicKey)))) #Tag \
      \(try uri(.note(quoted.id))) see \(try uri(.nevent(EventPointer(id: other.id)))) https://example.com/page
      """
    let post = try #require(HomePost(event: note(alice, 10, content)))
    #expect(post.quote == quoted.postName)
    #expect(
      post.runs == [
        .text("hi "), .mention(bob.publicKey), .text(" and "), .mention(carol.publicKey), .text(" "),
        .hashtag("#Tag"), .text(" see "), .note(.id(other.id)), .text(" "),
        .link(label: "example.com/page", url: "https://example.com/page"),
      ])
    #expect(post.mentions == [bob.publicKey, carol.publicKey])
  }

  /// An address no screen shows is short and opens its page on the web. An article after the one the card shows opens
  /// its page here.
  @Test func anAddressIsAShortLinkToItsPageOnTheWeb() throws {
    func address(_ kind: Int, _ name: String) -> AddressPointer {
      AddressPointer(coordinate: EventCoordinate(kind: kind, pubkey: bob.publicKey, identifier: name))
    }
    func link(_ entity: NIP19Entity) throws -> HomeTextRun {
      let code = try entity.bech32()
      return .link(label: "\(code.prefix(12))…\(code.suffix(4))", url: "https://njump.me/\(code)")
    }
    let stream = NIP19Entity.naddr(address(30_311, "a-stream"))
    let post = try #require(HomePost(event: note(alice, 11, "watch \(try uri(stream)) now")))
    #expect(post.runs == [.text("watch "), try link(stream), .text(" now")])
    #expect(post.quote == nil && post.card == nil)

    let first = address(30_023, "first")
    let second = address(30_023, "second")
    let text = "\(try uri(.naddr(first))) and \(try uri(.naddr(second)))"
    let two = try #require(HomePost(event: note(alice, 12, text)))
    #expect(two.quote == .address(first.coordinate))
    #expect(
      two.runs == [.text("and "), .note(.address(second.coordinate), hints: NoteHints(author: bob.publicKey))])
  }

  /// Nothing is drawn beside a message: the picture's link and the note stay in its text.
  @Test func aMessageKeepsItsPicturesAndNotesAsLinks() throws {
    let quoted = note(bob, 1, "quoted")
    let picture = "https://example.com/a.png"
    #expect(
      HomeTextRun.runs(of: "look \(picture)\n\(try uri(.note(quoted.id)))") == [
        .text("look "), .link(label: "example.com/a.png", url: picture), .text("\n"), .note(.id(quoted.id)),
      ])
  }

  @Test(arguments: [
    ("https://example.com", "example.com"), ("https://example.com/", "example.com"),
    ("https://www.example.com/a?b=c", "example.com/a?b=c"),
    ("https://example.com/a-path/that-goes-on/and-on/and-on", "example.com/a-path/that-goes-on…"),
    // The host it opens, never the user name before it, and the end of a host too long to show.
    ("https://bank.example@evil.example/login", "evil.example/login"),
    ("https://bank.example.a-very-long-name-that-goes-on.evil.example/", "…ery-long-name-that-goes-on.evil.example"),
    ("http://example.com:8080/x", "example.com:8080/x"),
  ])
  func aLinkShowsItsHostAndTheStartOfItsPath(_ url: String, _ label: String) {
    let shown = HomeTextRun.linkLabel(url)
    if label.hasPrefix("…") {
      #expect(shown.hasPrefix("…") && shown.hasSuffix(".evil.example"))
    } else {
      #expect(shown == label)
    }
    #expect(shown.count <= HomeTextRun.linkLabelLength)
  }

  /// The profile of a person a text names is asked for until it is stored; its name then changes the row's layout,
  /// which the timeline declares, wherever the text shows: in the post, in a repost's target and in a quote card.
  @Test func aMentionedPersonsNameChangesTheLayoutOfEveryRowThatShowsIt() throws {
    let text = "thanks \(try uri(.npub(carol.publicKey)))"
    let target = note(bob, 5, text)
    let rows = [
      note(alice, 10, text), alice.sign(createdAt: 11, kind: 6, tags: [["e", target.id.hex]], content: ""),
      note(alice, 12, "quoting", tags: [["q", target.id.hex]]),
    ]
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start(rows, context: [target, profile(alice, 1, "Alice"), profile(bob, 1, "Bob")], cut: false)
    let before = try rows.map { try #require(home.post($0.id)) }
    for post in before {
      #expect(post.resolveJobs(ready: { _, _ in true }, loadable: everything) == [.profile(carol.publicKey)])
    }
    let update = home.ingest([profile(carol, 20, #"Carol\nof the\nlong name that goes on and on"#)])
    #expect(Set(update.resolved) == Set(rows.map(\.id)))
    for (row, old) in zip(rows, before) {
      let post = try #require(home.post(row.id))
      #expect(post.rowLayout(loadable: everything) != old.rowLayout(loadable: everything))
      #expect(post.resolveJobs(ready: { _, _ in true }, loadable: everything).isEmpty)
      let shown = post.repostedPost ?? post.quotedPost ?? post
      #expect(shown.mentionNames == [carol.publicKey: "Carol of the long name that g…"])
    }
    // A post accepted later has the name from its first measure.
    let later = note(alice, 30, text)
    _ = home.ingest([later])
    #expect(home.post(later.id)?.mentionNames.count == 1)
  }

  /// A tap on the cover shows the note, a change of layout even when it holds nothing but text.
  @Test func aRevealUncoversAPostAndTheNoteARepostDraws() throws {
    let covered = note(bob, 5, "the end of the story", tags: [["content-warning", "spoiler"]])
    let own = note(alice, 10, "mine", tags: [["content-warning", ""]])
    let shared = alice.sign(createdAt: 11, kind: 6, tags: [["e", covered.id.hex]], content: "")
    let plain = note(alice, 12, "plain")
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([own, shared, plain], context: [covered], cut: false)
    for row in [own, shared] {
      let before = home.post(row.id)?.rowLayout(loadable: everything)
      #expect(home.revealPost(of: row.id) == [row.id])
      let post = try #require(home.post(row.id))
      #expect(!(post.repostedPost ?? post).isCovered)
      #expect(post.rowLayout(loadable: everything) != before)
      #expect(home.revealPost(of: row.id).isEmpty)
    }
    #expect(home.revealPost(of: plain.id).isEmpty)
  }
}
