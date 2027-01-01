import Compose
import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The preview of what is written (docs/spec.md, "The composer"): what Post sends, drawn from what the device has.
extension ComposerWritingTests {
  private static let (cat, wave) = ("https://media.example.com/cat.png", "https://media.example.com/wave.png")

  /// Of two emoji one is picked and one typed, and somebody is named.
  @Test func thePreviewOfAThreadIsWhatIsPosted() async throws {
    let writer = try await writer()
    composer.backend.timelineStore = FixtureEventStore([
      Self.hanako.sign(createdAt: 1, kind: 0, content: #"{"name":"ハナコ"}"#),
      ComposerModelTests.signer.sign(
        createdAt: 5, kind: EmojiLists.listKind, tags: [["emoji", "cat", Self.cat], ["emoji", "wave", Self.wave]],
        content: ""),
    ])
    let model = ComposerModel(
      writer: writer, place: .newPost, mentioning: ComposedPerson(key: Self.hanako.publicKey, name: "ハナコ"))
    await model.open()
    model.insert(ReactionEmoji(try #require(CustomEmoji(tag: ["emoji", "cat", Self.cat]))))
    model.text += " :wave: :none:"
    model.addPost()
    #expect(await model.preview(from: nil)?.posts.count == 1, "an empty post is none")
    model.text = "and :wave: again"

    let preview = try #require(await model.preview(from: nil))
    #expect(await composer.sync.published.isEmpty)
    #expect(model.thread.posts.count == 2 && model.index == 1, "the writing goes on where it was")
    let shown = preview.source.drafts.compactMap { preview.source.post($0) }
    #expect(shown.map(\.emoji) == [["cat": Self.cat, "wave": Self.wave], ["wave": Self.wave]])
    #expect(shown.first?.mentionNames[Self.hanako.publicKey] == "ハナコ")
    #expect(shown.allSatisfy { $0.author == ComposerModelTests.signer.publicKey && $0.profile?.isStored == true })

    await model.post()
    let posted = await composer.sync.published
    #expect(preview.posts.map(\.content) == posted.map(\.content) && posted.count == 2)
    #expect(preview.posts.first?.tags == posted.first?.tags)
    #expect(preview.posts.last?.tags(named: "emoji") == posted.last?.tags(named: "emoji"))
  }

  /// The line over the tools shows the emoji that go out with a picture, also those that were typed: one of the
  /// account's own, and the picture of somebody this device knows.
  @Test func theEmojiOverTheToolsAreThoseThatArePosted() async throws {
    let writer = try await writer()
    composer.backend.timelineStore = FixtureEventStore([
      Self.hanako.sign(createdAt: 1, kind: 0, content: #"{"picture":"https://media.example.com/hanako.png"}"#),
      ComposerModelTests.signer.sign(
        createdAt: 5, kind: EmojiLists.listKind, tags: [["emoji", "wave", Self.wave]], content: ""),
    ])
    let model = await composer.open(.newPost, writer)
    let (hanako, stranger) = (
      try NIP19Entity.npub(Self.hanako.publicKey).bech32(), try NIP19Entity.npub(Self.namesake.publicKey).bech32()
    )
    model.text = ":wave: :none: :\(hanako): :\(stranger):"
    await model.readEmoji()
    let shown = try #require(model.reach?.emoji)
    #expect(shown.map(\.shortcode) == ["wave", hanako])
    await model.post()
    #expect(await composer.sync.published.first?.customEmoji == shown)
  }

  /// Its picture is here and has no address yet: nothing is uploaded, and no site is asked for the made-up one.
  @Test func thePreviewShowsAPictureOfTheDraftWithoutAskingForIt() async throws {
    let writer = try await writer()
    let face = "https://media.example.com/me.png"
    composer.backend.timelineStore = FixtureEventStore([
      ComposerModelTests.signer.sign(createdAt: 1, kind: 0, content: #"{"picture":"\#(face)"}"#)
    ])
    let model = await composer.open(.newPost, writer)
    model.text = "look https://site.example.com/page"
    await model.addPictures(ComposerPicturesTests.picks(1))
    let sites = PictureSites()
    let preview = try #require(await model.preview(from: sites.cache()))
    let post = try #require(preview.source.drafts.first.flatMap { preview.source.post($0) })
    guard case .media(let media) = post.body, let address = media.first?.url else {
      Issue.record("the picture is not in the post")
      return
    }
    #expect(preview.pictures.addresses == [address] && preview.pictures.images[address] != nil)
    #expect(post.resolved.linkRead && preview.hasLinkCard, "its card waits for no page")

    preview.source.appeared(post.id)
    for (url, use) in [(address, ImageUse.media), (face, .avatar)] {
      preview.source.perform(.load(.image(url, use)))
    }
    await eventually { sites.asked[face] != nil }
    #expect(sites.asked.keys.sorted() == [face])
    #expect(composer.backend.pictures.server.asked == 0 && model.pictures.items.first?.upload == nil)
  }

  /// The address of a picture stands in the text: its site would hear of a post that may never go out.
  @Test func aPictureOfAnAddressInTheTextLoadsOnlyAtATap() async throws {
    let writer = try await writer()
    let (face, typed) = ("https://media.example.com/me.png", "https://media.example.com/typed.png")
    composer.backend.timelineStore = FixtureEventStore([
      ComposerModelTests.signer.sign(createdAt: 1, kind: 0, content: #"{"picture":"\#(face)"}"#)
    ])
    let model = await composer.open(.newPost, writer)
    model.text = "look \(typed)"
    let sites = PictureSites()
    let preview = try #require(await model.preview(from: sites.cache()))
    preview.source.appeared(try #require(preview.source.drafts.first))
    await eventually { sites.asked[face] != nil }
    try await Task.sleep(for: .milliseconds(100))
    #expect(sites.asked.keys.sorted() == [face])
    preview.source.perform(.load(.image(typed, .media)))
    await eventually { sites.asked[typed] == 1 }
  }

  /// The quoted post is on this device, and nothing is known of who wrote it: no relay is asked for them, so their planet
  /// is there at once.
  @Test func thePreviewShowsTheQuotedPost() async throws {
    let model = await composer.open(.quote(of: ComposerModelTests.post.id), try await writer())
    model.text = "this one"
    let preview = try #require(await model.preview(from: nil))
    let quoted = try #require(preview.source.drafts.first.flatMap { preview.source.post($0) }?.card?.post)
    #expect(quoted.text == ComposerModelTests.post.content && quoted.profile?.isStored == true)
  }

  /// One with a private key in it is shown with the reason, as when it is posted.
  @Test func aPostThatWouldBeRefusedHasNoPreview() async throws {
    let model = await composer.open(.newPost, try await writer())
    model.text = "nsec1" + String(repeating: "q", count: 58)
    model.addPost()
    model.text = "harmless"
    #expect(await model.preview(from: nil) == nil)
    #expect(model.index == 0 && model.problem != nil)
  }
}
