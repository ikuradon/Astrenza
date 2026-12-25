import Compose
import Foundation
import NostrCrypto
import NostrKit
import Pictures
import Store
import Synchronization
import Testing

@testable import Astrenza

/// Threads and the drafts of the composer (docs/spec.md, "Threads" and "Drafts"): nothing is lost and nothing goes out
/// twice.
@MainActor @Suite(.hangCap)
struct ComposerThreadTests {
  let composer = ComposerModelTests()
  let pictures = ComposerPicturesTests()
  private var sync: FakeSync { composer.sync }

  /// A composer with these posts.
  private func thread(_ texts: String..., by writer: AccountWriter, at place: DraftPlace = .newPost) async
    -> ComposerModel
  {
    let model = await composer.open(place, writer)
    model.text = texts[0]
    for text in texts.dropFirst() {
      model.addPost()
      model.text = text
    }
    return model
  }

  private static func answered(_ event: Event) -> [String?] { event.tags(named: "e").map(\.value) }

  @Test func eachPostAnswersTheOneBefore() async throws {
    let writer = try await composer.writer()
    let model = await thread("one", "two", " ", "three", by: writer)
    #expect(model.index == 2, "nothing goes on after an empty post")
    #expect(model.thread.posts.map(\.text) == ["one", "two", "three"])
    await model.post()
    #expect(model.isPosted && model.problem == nil)
    let posts = await sync.published
    #expect(posts.map(\.content) == ["one", "two", "three"])
    let ids = posts.map(\.id.hex)
    #expect(posts.map(Self.answered) == [[], [ids[0]], [ids[0], ids[1]]])
    #expect(posts.map(\.createdAt) == [1_700_000_100, 1_700_000_101, 1_700_000_102])
    #expect(await composer.open(.newPost, writer).thread == ThreadDraft())
  }

  @Test func theRestOfAThreadGoesOnWhereItStopped() async throws {
    let writer = try await composer.writer()
    let store = FixtureEventStore([ComposerModelTests.post])
    composer.backend.timelineStore = store
    let model = await thread("one", "two", "three", by: writer, at: .reply(to: ComposerModelTests.post.id))
    await sync.failPublishing(with: .storeFailed("full"), after: 1)
    await model.post()
    #expect(model.problem == .threadStopped(sent: 1, .notStored) && !model.isPosted)
    #expect(model.text == "two" && model.canPost)
    model.keepDraft()
    let first = try #require(await sync.published.first)
    store.add([first])

    // The app was started again meanwhile.
    await writer.drafts.written()
    await sync.failPublishing(with: nil)
    let again = await composer.open(.reply(to: ComposerModelTests.post.id), writer)
    #expect(again.thread.posts.map(\.text) == ["two", "three"] && again.above == first.id)
    await again.post()
    #expect(again.isPosted)
    let posts = await sync.published
    #expect(posts.map(\.content) == ["one", "two", "three"])
    #expect(Self.answered(posts[1]).last == first.id.hex && Self.answered(posts[2]).last == posts[1].id.hex)
  }

  /// The app ended right after a post was handed over: the draft that is left does not have it any more. One that did not
  /// get so far is still there.
  @Test func aPostThatIsOutIsNotPostedAgain() async throws {
    let writer = try await composer.writer()
    var draft: ThreadDraft = "one"
    draft.add(after: 0)
    draft[1].text = "two"
    let out = ComposerModelTests.signer.sign(createdAt: 10, kind: 1, content: "one")
    draft.signed = out.id
    writer.saveDraft(draft, at: .newPost)
    #expect(await composer.open(.newPost, writer).thread.posts.map(\.text) == ["one", "two"])
    writer.saveDraft(draft, at: .newPost)
    composer.backend.timelineStore = FixtureEventStore([out])
    let model = await composer.open(.newPost, writer)
    #expect(model.thread.posts.map(\.text) == ["two"] && model.above == out.id)
    #expect(await writer.draft(at: .newPost).signed == nil)
  }

  /// The store keeps a post its author deleted. The rest does not answer it: it stands where the thread did, also when the
  /// post was deleted with another app while the composer is open.
  @Test(arguments: [false, true])
  func theRestDoesNotAnswerADeletedPost(isReply: Bool) async throws {
    let writer = try await composer.writer()
    let answered = isReply ? ComposerModelTests.post.id : nil
    let place = answered.map(DraftPlace.reply) ?? .newPost
    let out = ComposerModelTests.signer.sign(createdAt: 10, kind: 1, content: "one")
    let deletion = ComposerModelTests.signer.sign(createdAt: 11, kind: 5, tags: [["e", out.id.hex]], content: "")
    let store = FixtureEventStore([ComposerModelTests.post, out])
    composer.backend.timelineStore = store
    var draft: ThreadDraft = "one"
    draft.add(after: 0)
    draft[1].text = "two"
    draft.firstIsOut(as: out.id)
    writer.saveDraft(draft, at: place)
    let model = await composer.open(place, writer)
    #expect(model.above == out.id)
    store.add([deletion])
    #expect(await composer.open(place, writer).above == answered)
    await model.post()
    #expect(model.isPosted)
    let posts = await sync.published
    #expect(posts.map(\.content) == ["two"])
    #expect(posts.first.map(Self.answered) == (answered.map { [$0.hex] } ?? []))
  }

  @Test func nothingIsOutWhenOneWouldBeRefused() async throws {
    let model = await thread("one", "my key: \(FixtureData.writerNsec)", "three", by: try await composer.writer())
    model.show(0)
    await model.post()
    #expect(model.problem == .refused(.containsPrivateKey) && model.index == 1)
    #expect(await sync.published.isEmpty)
  }

  /// Each post has its own pictures; a file two of them have is uploaded once.
  @Test func thePicturesOfAThreadGoWithTheirPosts() async throws {
    let writer = try await pictures.writer()
    let model = await pictures.open(writer)
    model.text = "one"
    await model.addPictures(ComposerPicturesTests.picks(1, 2))
    model.addPost()
    await model.addPictures(ComposerPicturesTests.picks(1))
    model.addPost()
    await model.addPictures(ComposerPicturesTests.picks(3))
    model.removePost()
    let files = model.pictures.items.map(\.sha256)
    #expect(files.count == 3 && files[0] == files[2])
    let again = await pictures.open(writer)
    #expect(again.pictures.items == model.pictures.items && again.index == 1)
    await again.post()
    #expect(again.isPosted && pictures.server.uploads.count == 2)
    let posts = await pictures.sync.published
    #expect(posts.map { $0.mediaAttachments.map(\.sha256) } == [[files[0], files[1]], [files[0]]])
    #expect(try writer.pictures().files.places().isEmpty)
  }

  @Test func picturesArePostedInTheOrderTheyWereGiven() async throws {
    let writer = try await pictures.writer()
    let model = await pictures.open(writer)
    await model.addPictures(ComposerPicturesTests.picks(1, 2, 3))
    let items = model.pictures.items
    model.pictures.move(items[2].id, before: items[0].id)
    model.pictures.move(items[0].id, before: nil)
    let again = await pictures.open(writer)
    #expect(again.pictures.items.map(\.id) == [items[2].id, items[1].id, items[0].id])
  }

  // MARK: Drafts

  @Test func aNewPostIsPutAsideForAnotherOne() async throws {
    let writer = try await pictures.writer()
    let model = await pictures.open(writer)
    model.text = "the first"
    await model.addPictures(ComposerPicturesTests.picks(1))
    #expect(await model.leave(puttingAside: true))
    let second = await pictures.open(writer)
    #expect(second.text.isEmpty && second.pictures.items.isEmpty)
    second.text = "the second"
    second.keepDraft()

    let list = ComposerDraftList(writer: writer, besides: .newPost)
    await list.read()
    let aside = try #require(list.entries.first)
    #expect(list.entries.count == 1 && aside.text == "the first" && aside.pictures == 1)
    let opened = await pictures.open(writer, aside.place)
    #expect(opened.text == "the first" && opened.pictures.items == model.pictures.items)
    await opened.post()
    #expect(opened.isPosted)
    await list.read()
    #expect(list.entries.isEmpty)
    #expect(await pictures.open(writer).text == "the second")
  }

  /// The store is busy with something long: the app goes on meanwhile, and what was typed last is what is kept.
  @Test func aBusyStoreHoldsNothingUpAndKeepsTheLastText() async throws {
    let store = BusyDrafts()
    let keeper = DraftKeeper(account: ComposerModelTests.signer.publicKey) { store }
    keeper.save("a", at: .newPost)
    await eventually { store.isWriting }
    keeper.save("ab", at: .newPost)
    keeper.save("other", at: .reply(to: ComposerModelTests.post.id))
    keeper.save("abc", at: .newPost)
    #expect(await keeper.draft(at: .newPost) == "abc")
    store.free()
    await keeper.written()
    #expect(store.written == ["a", "other", "abc"])
    #expect(await keeper.draft(at: .newPost) == "abc")
  }
}

/// A store whose first write waits until it is let go.
private final class BusyDrafts: ComposerDrafts {
  private let kept = MemoryComposerDrafts()
  private let gate = DispatchSemaphore(value: 0)
  private let writes = Mutex<[ThreadDraft]>([])
  private let writing = Mutex(false)

  var isWriting: Bool { writing.withLock { $0 } }
  var written: [ThreadDraft] { writes.withLock { $0 } }

  func free() { gate.signal() }

  func saveDraft(_ draft: ThreadDraft, at place: DraftPlace, account: PublicKey) throws {
    let isFirst = writing.withLock { writing in
      defer { writing = true }
      return !writing
    }
    if isFirst { gate.wait() }
    writes.withLock { $0.append(draft) }
    try kept.saveDraft(draft, at: place, account: account)
  }

  func draft(at place: DraftPlace, account: PublicKey) -> ThreadDraft? { kept.draft(at: place, account: account) }
  func drafts(account: PublicKey) -> [KeptDraft] { kept.drafts(account: account) }
  func removeDraft(at place: DraftPlace, account: PublicKey) { kept.removeDraft(at: place, account: account) }
}
