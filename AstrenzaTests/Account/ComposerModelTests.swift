import NostrKit
import NostrTestSupport
import ResolverCore
import Resolvers
import Store
import SwiftUI
import Sync
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The composer's text (docs/spec.md, W1, W2 and W7): kept until it is posted, and posted once.
@MainActor @Suite(.hangCap)
struct ComposerModelTests {
  static let signer = AccountWriterTests.signer
  static let post = AccountWriterTests.post

  let backend = FakeBackend()
  let sync = FakeSync()

  func writer() async throws -> AccountWriter {
    backend.timelineStore = FixtureEventStore([Self.post])
    try backend.keys.save(Self.signer.accountKey, for: Self.signer.publicKey)
    let writer = AccountWriter(
      account: Self.signer.publicKey, activity: OwnActivityModel(account: Self.signer.publicKey), backend: backend,
      now: { 1_700_000_100 })
    await writer.attach(sync)
    return writer
  }

  func open(_ place: DraftPlace, _ writer: AccountWriter) async -> ComposerModel {
    let model = ComposerModel(writer: writer, place: place)
    await model.open()
    return model
  }

  @Test func aTextNotPostedIsTheDraftOfItsPlace() async throws {
    let writer = try await writer()
    let model = await open(.reply(to: Self.post.id), writer)
    model.text = "half an answer"
    model.keepDraft()
    #expect(await open(.reply(to: Self.post.id), writer).text == "half an answer")
    #expect(await open(.newPost, writer).text.isEmpty)
    // Emptied, nothing is left of it.
    model.text = " \n"
    model.keepDraft()
    #expect(await open(.reply(to: Self.post.id), writer).text.isEmpty)
  }

  @Test func aPostedTextIsPostedOnceAndLeavesNoDraft() async throws {
    let writer = try await writer()
    let model = await open(.newPost, writer)
    #expect(!model.canPost)
    model.text = "hello"
    model.keepDraft()
    async let first: Void = model.post()
    async let second: Void = model.post()
    _ = await (first, second)
    // While the sheet goes away: another tap, and the last chance to keep a draft.
    await model.post()
    model.keepDraft()
    #expect(await sync.published.map(\.content) == ["hello"])
    #expect(model.isPosted && !model.canPost)
    #expect(await open(.newPost, writer).text.isEmpty)
  }

  /// Nobody hears which app somebody uses unless they chose that: then the signed post itself says it.
  @Test func aPostNamesTheAppOnlyWhenThatIsChosen() async throws {
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    for names in [false, true] {
      AppPreferences.shared = AppPreferences(store: MemoryPreferences())
      AppPreferences.shared.namesApp = names
      let model = await open(.newPost, try await writer())
      model.text = "hello \(names)"
      await model.post()
      let post = try #require(await sync.published.last)
      #expect(post.content == "hello \(names)")
      #expect(post.tags(named: "client").map(\.value) == (names ? [AppMetadata.displayName] : []))
    }
  }

  @Test func aReplyAnswersItsPost() async throws {
    let model = await open(.reply(to: Self.post.id), try await writer())
    await model.readSurroundings()
    guard case .post(let answered) = model.subject else {
      Issue.record("the answered post is not shown")
      return
    }
    #expect(answered.text == "a post")
    model.text = "an answer"
    await model.post()
    let reply = try #require(await sync.published.first)
    #expect(reply.tags(named: "e").map(\.value) == [Self.post.id.hex])
  }

  /// Nothing is stored about the account: its avatar is its planet once that is known, not the colour that stands while
  /// a profile may come.
  @Test func anAccountWithoutAProfileHasItsPlanet() async throws {
    let model = await open(.newPost, try await writer())
    let account = Self.signer.publicKey
    #expect(!ResolverDisplay().standsIn(for: account, model.author.profile))
    await model.readSurroundings()
    #expect(ResolverDisplay().standsIn(for: account, model.author.profile))
  }

  /// No list draws the account's picture any more, and the sheet shows it all the same.
  @Test func theComposerLoadsTheAccountsPictureItself() async throws {
    let display = ResolverDisplay.shared
    let saved = display.images
    defer { display.images = saved }
    display.images = nil
    let picture = "https://media.example.com/composer.png"
    ImageCache.app.keep(HomeResolverLayoutTests.picture(width: 240, height: 240), for: picture, .avatar)
    let writer = try await writer()
    backend.timelineStore = FixtureEventStore([
      Self.signer.sign(createdAt: 1, kind: 0, content: #"{"picture":"\#(picture)"}"#)
    ])
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 370, height: 500)
    window.rootViewController = UIHostingController(rootView: ComposerView(writer: writer, place: .newPost))
    window.isHidden = false
    defer { window.isHidden = true }
    await eventually { HomeLatePictureTests.showsThePicture(window) }
    #expect(HomeLatePictureTests.showsThePicture(window))
  }

  @Test func aQuoteShowsItsPostAndHasADraftOfItsOwn() async throws {
    let writer = try await writer()
    let reply = await open(.reply(to: Self.post.id), writer)
    reply.text = "an answer"
    reply.keepDraft()
    let model = await open(.quote(of: Self.post.id), writer)
    #expect(model.text.isEmpty)
    await model.readSurroundings()
    guard case .post = model.subject else {
      Issue.record("the quoted post is not shown")
      return
    }
    model.text = "look"
    await model.post()
    let quote = try #require(await sync.published.first)
    #expect(quote.content.hasPrefix("look\nnostr:nevent1"))
    #expect(quote.tags(named: "q").map(\.value) == [Self.post.id.hex])
  }

  @Test func aTextThatCouldNotBePostedStays() async throws {
    let writer = try await writer()
    await sync.failPublishing(with: .noWriteRelays)
    let model = await open(.newPost, writer)
    model.text = "hello"
    await model.post()
    #expect(model.problem == .noWriteRelays && model.text == "hello" && model.canPost)
    #expect(await open(.newPost, writer).text == "hello")
    await sync.failPublishing(with: nil)
    await model.post()
    #expect(model.problem == nil && model.isPosted)
  }

  /// The text is refused, and the draft that is kept of it goes into the store without the key.
  @Test func aPrivateKeyIsNeitherPostedNorKept() async throws {
    let writer = try await writer()
    let model = await open(.newPost, writer)
    model.text = "my key: \(FixtureData.writerNsec)"
    await model.post()
    #expect(model.problem == .refused(.containsPrivateKey))
    #expect(model.problem?.message.contains("nsec1") == false)
    #expect(await sync.published.isEmpty)
    #expect(await open(.newPost, writer).text == "my key: ")
  }
}
