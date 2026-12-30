import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "kinds-alice")
private let bob = TestSigner(label: "kinds-bob")
private let me = TestSigner(label: "kinds-me")
private let harbour = "https://media.example.com/harbour"
private let ferry = "https://media.example.com/ferry.webp"

/// Picture posts (kind 20) and comments (kind 1111) that a post names: drawn as posts in its card, in the line that says
/// what it answers and in its conversation, and never a row of a timeline.
struct OtherPostKindsTests {
  private static let shapes: [NostrKit.Tag] = [
    ["imeta", "url \(harbour)", "m image/jpeg", "dim 1600x1200", "alt Lamps along a quay"], ["imeta", "url \(ferry)"],
  ]

  private func pictures(_ text: String = "after the last train", tags: [NostrKit.Tag] = []) -> Event {
    bob.sign(createdAt: 100, kind: 20, tags: [["title", "The harbour"]] + Self.shapes + tags, content: text)
  }

  private func note(_ second: Int64, _ content: String = "look", tags: [NostrKit.Tag]) -> Event {
    alice.sign(createdAt: second, kind: 1, tags: tags, content: content)
  }

  private func comment(_ second: Int64, on start: Event, answering parent: Event) -> Event {
    bob.sign(
      createdAt: second, kind: 1111,
      tags: [
        ["E", start.id.hex, "wss://start.example.com", start.pubkey.hex], ["K", "\(start.kind)"],
        ["e", parent.id.hex, "wss://parent.example.com", parent.pubkey.hex], ["k", "\(parent.kind)"],
      ], content: "a comment")
  }

  private func home(_ rows: [Event], context: [Event] = [], muted: Set<EventID>? = nil) -> HomeMaterializer {
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = home.start(rows, context: context, cut: false, muted: muted)
    return home
  }

  @Test func aQuotedPicturePostShowsItsTitleItsTextAndItsPictures() throws {
    let picture = pictures()
    let quoting = note(200, tags: [["q", picture.id.hex]])
    var home = home([quoting])
    let waiting = home.post(quoting.id)?.rowLayout { _ in true }
    // It came late: the row grows, as for every note that does.
    #expect(home.ingest([picture]).resolved == [quoting.id])
    let shown = try #require(home.post(quoting.id)?.quotedPost)
    #expect(shown.text == "The harbour\nafter the last train")
    let first = HomeMedia(url: harbour, isVideo: false, width: 1600, height: 1200, alt: "Lamps along a quay")
    #expect(shown.body == .media([first, HomeMedia(url: ferry, isVideo: false)]))
    #expect(home.post(quoting.id)?.rowLayout { _ in true } != waiting)
    #expect(home.order.map(\.id) == [quoting.id], "it is no row of its own")
  }

  @Test(arguments: [("", "The harbour"), ("The harbour at night", "The harbour at night")])
  func aTitleShowsOnce(text: String, shown: String) {
    #expect(HomePost(event: pictures(text))?.text == shown)
  }

  @Test func aWarningCoversAPicturePost() throws {
    let picture = pictures(tags: [["content-warning", "height"]])
    let quoting = note(200, tags: [["q", picture.id.hex]])
    let shown = try #require(home([quoting], context: [picture]).post(quoting.id))
    #expect(shown.quotedPost?.isCovered == true && shown.quotedPost?.contentWarning == "height")
    let jobs = shown.resolveJobs(ready: { _, _ in false }, loadable: { _ in true })
    #expect(jobs == [.profile(alice.publicKey), .profile(bob.publicKey)], "no picture of it is loaded")
  }

  /// Its author, a word of its title, a hashtag, and the conversation a comment is in.
  @Test func theMutesHoldForThem() {
    let picture = pictures(tags: [["t", "night"]])
    let remark = comment(150, on: picture, answering: picture)
    func muted(_ item: MuteItem) -> Set<EventID> {
      MuteRules([item], account: me.publicKey, at: 0, version: 1).muted(among: [picture, remark])
    }
    #expect(muted(MuteItem(kind: .person, value: bob.publicKey.hex)) == [picture.id, remark.id])
    #expect(muted(MuteItem(kind: .word, value: "harbour")) == [picture.id])
    #expect(muted(MuteItem(kind: .hashtag, value: "night")) == [picture.id])
    #expect(muted(MuteItem(kind: .conversation, value: picture.id.hex)) == [picture.id, remark.id])
    let quoting = note(200, tags: [["q", picture.id.hex]])
    let shown = home([quoting], context: [picture], muted: [picture.id]).post(quoting.id)
    #expect(shown?.card?.state == .muted && shown?.quotedPost == nil)
  }

  @Test(arguments: [6, 16]) func aRepostDrawsThem(kind: Int) throws {
    let picture = pictures()
    let repost = alice.sign(createdAt: 200, kind: kind, tags: [["e", picture.id.hex], ["k", "20"]], content: "")
    #expect(HomePost(event: repost)?.repostTarget == picture.id)
    #expect(HomeCondition(.media).allows(picture, languages: PostLanguages()), "a timeline of pictures has it")
    guard kind == 6 else { return }
    #expect(home([repost], context: [picture]).post(repost.id)?.repostedPost?.text.hasPrefix("The harbour") == true)
  }

  /// A client that marks nothing names what it answers with a plain `e` tag.
  @Test func theLineSaysWhatAPostAnswersAlsoWhenThatIsAPicturePost() throws {
    let picture = pictures()
    let answer = note(200, tags: [["e", picture.id.hex]])
    let line = try #require(home([answer], context: [picture]).post(answer.id)?.answered)
    #expect(line.card.post?.runs == [.text("The harbour after the last train")])
    let remark = comment(150, on: picture, answering: picture)
    #expect(HomePost(event: remark)?.text == "a comment")
    #expect(HomePost(event: remark)?.answered?.id == picture.id)
  }

  @Test func theConversationGoesUpThroughThem() {
    let picture = pictures()
    let first = comment(150, on: picture, answering: picture)
    let second = comment(160, on: picture, answering: first)
    let opened = note(200, tags: [["e", second.id.hex, "", "reply"]])
    let thread = PostThread(opened: opened.id, notes: ConversationNotes([opened, second, first, picture]))
    #expect(thread.parents.map(\.id) == [picture.id, first.id, second.id])
    #expect(thread.parents.allSatisfy { $0.missing == nil })
    // What a comment names and is not stored is looked for where its tags say.
    let missing = PostThread(opened: second.id, notes: ConversationNotes([second]))
    #expect(missing.wanted[first.id]?.explicit == ["wss://parent.example.com"])
    #expect(missing.wanted[picture.id]?.author == bob.publicKey)
  }

  /// The others stay a line with their kind.
  @Test func aVideoAnArticleAndAPollAreNotDrawn() {
    for kind in PostKinds.named where !PostKinds.drawn.contains(kind) {
      let other = bob.sign(createdAt: 100, kind: kind, tags: [["d", "a"]], content: "words")
      let quoting = note(200, tags: [["q", other.id.hex]])
      let card = home([quoting], context: [other]).post(quoting.id)?.card
      #expect(card?.note?.isSupported == false && card?.note?.text.isEmpty == true && card?.post == nil, "\(kind)")
    }
  }
}
