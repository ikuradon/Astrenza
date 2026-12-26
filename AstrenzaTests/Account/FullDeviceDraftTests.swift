import Compose
import NostrKit
import Store
import Testing

@testable import Astrenza

/// Drafts on a device without room for them (docs/spec.md, W7): nothing is lost without a word, and nothing goes out twice.
@MainActor @Suite(.hangCap)
struct FullDeviceDraftTests {
  let composer = ComposerModelTests()
  let pictures = ComposerPicturesTests()
  private var drafts: MemoryComposerDrafts { composer.backend.texts }

  /// A thread of two posts that is stored.
  private func thread(_ writer: AccountWriter) async -> ComposerModel {
    let model = await composer.open(.newPost, writer)
    model.text = "one"
    model.addPost()
    model.text = "two"
    model.keepDraft()
    await writer.drafts.written()
    return model
  }

  @Test func aDraftThatIsNotSavedIsToldAndStaysWhileTheAppRuns() async throws {
    let writer = try await composer.writer()
    drafts.setRoom(0)
    let model = await composer.open(.newPost, writer)
    model.text = "a long text"
    model.keepDraft()
    await eventually { model.problem == .draftNotKept }
    // As the sheet closes.
    model.close()
    await eventually { writer.problem == .draftNotKept }
    let again = await composer.open(.newPost, writer)
    #expect(again.text == "a long text" && writer.untold == .draftNotKept)
    let list = ComposerDraftList(writer: writer, besides: .reply(to: ComposerModelTests.post.id))
    await list.read()
    #expect(list.entries.map(\.text) == ["a long text"])
    // There is room again, and nothing was typed meanwhile.
    drafts.setRoom(1)
    again.close()
    await writer.drafts.written()
    #expect(drafts.draft(at: .newPost, account: writer.account) == "a long text")
  }

  /// "Keep this and write another": without room for the copy the text stays where it is.
  @Test func aNewPostThatCannotBePutAsideStays() async throws {
    let writer = try await pictures.writer()
    let drafts = pictures.backend.texts
    let model = await composer.open(.newPost, writer)
    model.text = "a long text"
    await model.addPictures(ComposerPicturesTests.picks(1))
    await writer.drafts.written()
    drafts.setRoom(0)
    #expect(await !model.leave(puttingAside: true))
    #expect(model.problem == .noRoomForDraft && model.isOpen && model.text == "a long text")
    #expect(await writer.drafts.all().map(\.place) == [.newPost])
    let again = await composer.open(.newPost, writer)
    #expect(again.text == "a long text" && again.pictures.items.count == 1)
    // Nor does the writing go on with another draft while this one is not saved.
    model.text += ", and more"
    #expect(await !model.leave())
    #expect(model.problem == .draftNotKept && model.text == "a long text, and more")
    drafts.setRoom(2)
    #expect(await model.leave(puttingAside: true))
    #expect(await writer.drafts.all().map(\.draft.posts[0].text) == ["a long text, and more"])
    #expect(await composer.open(.newPost, writer).text.isEmpty)
  }

  /// What a post was signed as could not be written down: it does not go out, or it would again after a relaunch.
  @Test func aPostThatCannotBeNotedIsNotSent() async throws {
    let writer = try await composer.writer()
    let model = await thread(writer)
    drafts.setRoom(0)
    await model.post()
    #expect(model.problem == .notStored && !model.isPosted && model.thread.posts.map(\.text) == ["one", "two"])
    #expect(await composer.sync.published.isEmpty)
    drafts.setRoom(.max)
    await model.post()
    #expect(model.isPosted)
    #expect(await composer.sync.published.map(\.content) == ["one", "two"])
  }

  /// The device is full from the first post on: the rest is not stored, and all the same the app knows after a relaunch what
  /// is out.
  @Test func theRestIsFoundAgainAfterARelaunch() async throws {
    let model = await thread(try await composer.writer())
    drafts.setRoom(1)
    await model.post()
    #expect(model.problem == .threadStopped(sent: 1, .notStored) && model.thread.posts.map(\.text) == ["two"])
    let first = try #require(await composer.sync.published.first)

    composer.backend.draftKeepers = DraftKeepers()
    let next = try await composer.writer()
    composer.backend.timelineStore = FixtureEventStore([first])
    let again = await composer.open(.newPost, next)
    #expect(again.thread.posts.map(\.text) == ["two"] && again.above == first.id)
    drafts.setRoom(.max)
    await again.post()
    #expect(again.isPosted)
    #expect(await composer.sync.published.map(\.content) == ["one", "two"])
  }
}
