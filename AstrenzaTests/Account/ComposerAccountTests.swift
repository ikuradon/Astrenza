import Compose
import NostrKit
import NostrTestSupport
import Store
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Another account chosen in the composer (docs/spec.md, "The composer"): what is written stays, and goes out from the
/// account the pill names, with its pictures.
@MainActor @Suite(.hangCap)
struct ComposerAccountTests {
  private let shown = TestSigner(label: "composer-account-shown")
  private let other = TestSigner(label: "composer-account-other")
  private let alice = TestSigner(label: "composer-account-alice")
  private let backend: AccountsBackend
  private let post: Event

  init() throws {
    backend = AccountsBackend(author: alice.publicKey)
    post = alice.sign(createdAt: 100, kind: 1, content: "hello")
    backend.base.accounts = [shown.publicKey, other.publicKey]
    backend.currentAccount = shown.publicKey
    // Each has a store of its own: what the other one posts is not in it.
    backend.timelineStores = [shown.publicKey: RecordingStore([post]), other.publicKey: try GRDBStore()]
    for (signer, name) in [(shown, "Shown"), (other, "Other")] {
      try backend.base.keys.save(signer.accountKey, for: signer.publicKey)
      backend.base.entries[signer.publicKey] = AccountListEntry(account: signer.publicKey, name: name, canWrite: true)
      backend.base.pictures.savePictureServer("pictures.example.com", of: signer.publicKey)
    }
  }

  private func launched() async throws -> (AppModel, AccountWriter) {
    let model = AppModel(backend: backend)
    await model.launch()
    await model.refreshAccounts()
    let writer = try #require(model.tabs?.session.writer)
    await eventually { writer.sync != nil && backend.events[other.publicKey]?.last == .sends }
    return (model, writer)
  }

  private func open(_ writer: AccountWriter, _ place: DraftPlace = .newPost) async -> ComposerModel {
    let composer = ComposerModel(writer: writer, place: place)
    await composer.open()
    return composer
  }

  /// The first account got one picture onto a server before it failed: the second one uploads both itself.
  @Test func whatIsWrittenGoesOutFromTheChosenAccountAlone() async throws {
    let (app, writer) = try await launched()
    let composer = await open(writer, .reply(to: post.id))
    #expect(composer.author.choices.map(\.account) == [shown.publicKey, other.publicKey])
    composer.text = "an answer"
    composer.isProtected = true
    await composer.addPictures(ComposerPicturesTests.picks(1, 2))
    let server = backend.base.pictures.server
    server.refuse(2, with: .status(413))
    await composer.post()
    #expect(!composer.isPosted && server.uploads.map(\.account) == [shown.publicKey])

    await composer.write(as: other.publicKey)
    #expect(composer.writer.account == other.publicKey && composer.author.name == "Other")
    #expect(composer.text == "an answer" && composer.pictures.items.count == 2 && composer.problem == nil)
    #expect(composer.pictures.toUpload == 2)
    await composer.post()
    #expect(composer.isPosted)
    #expect(server.uploads.map(\.account) == [shown, other, other].map(\.publicKey))
    composer.close()
    await eventually { app.guests.isEmpty && app.closing.isEmpty }
    let sent = try #require(backend.published.first)
    #expect(backend.published.count == 1 && sent.pubkey == other.publicKey && sent.mediaAttachments.count == 2)
    #expect(sent.tags(named: "e").map(\.value) == [post.id.hex] && sent.isProtected)
    #expect(backend.doubled.isEmpty && app.problem == nil)
    #expect(await open(writer, .reply(to: post.id)).toKeep.isEmpty)
  }

  /// The ticks stay, and the account that posts it is nobody to tell.
  @Test func whoIsToldGoesAlongToAnotherAccount() async throws {
    let (_, writer) = try await launched()
    let composer = await open(writer, .reply(to: post.id))
    await composer.readSubject()
    let name = composer.draft.mention(other.publicKey, named: "Other", shortKey: "npub1")
    composer.text = "ask @\(name)"
    composer.tell(alice.publicKey, false)
    #expect(composer.reach?.people == [alice.publicKey, other.publicKey])
    #expect(composer.reach?.told == [other.publicKey])
    await composer.write(as: other.publicKey)
    #expect(composer.reach?.people == [alice.publicKey] && composer.reach?.told == [])
    await composer.post()
    composer.close()
    let sent = try #require(backend.published.first)
    #expect(sent.pubkey == other.publicKey && sent.tags(named: "p").isEmpty)
    #expect(sent.tags(named: "e").map(\.value) == [post.id.hex])
  }

  /// It is the draft of the account whose composer it was, and remembers who posts it; a tap on the first one gives it
  /// back.
  @Test func aDraftKeepsItsWordsItsPicturesAndItsAccount() async throws {
    let (app, writer) = try await launched()
    let composer = await open(writer)
    await composer.addPictures(ComposerPicturesTests.picks(1))
    await composer.write(as: other.publicKey)
    composer.text = "half a post"
    composer.close()
    await eventually { app.guests.isEmpty && app.closing.isEmpty }
    #expect(backend.base.texts.count(of: other.publicKey) == 0)

    let again = await open(writer)
    #expect(again.writer.account == other.publicKey && again.text == "half a post")
    #expect(again.pictures.items == composer.pictures.items)
    await again.write(as: shown.publicKey)
    #expect(again.writer === writer && again.text == "half a post" && again.pictures.items.count == 1)
    await again.post()
    again.close()
    #expect(backend.published.map(\.pubkey) == [shown.publicKey])
    // The next one begins with the account shown.
    #expect(await open(writer).writer === writer)
  }

  /// Nobody chooses the account a second time when its draft is opened again. Its first picture is on its server already
  /// and stays there; the second goes up in its name as well, and never in that of the account shown.
  @Test func anOpenedDraftUploadsAsTheAccountItRemembers() async throws {
    let (app, writer) = try await launched()
    let composer = await open(writer)
    await composer.write(as: other.publicKey)
    composer.text = "half a post"
    await composer.addPictures(ComposerPicturesTests.picks(1, 2))
    let server = backend.base.pictures.server
    server.refuse(2, with: .status(413))
    await composer.post()
    #expect(!composer.isPosted && server.uploads.map(\.account) == [other.publicKey])
    composer.close()
    await eventually { app.guests.isEmpty && app.closing.isEmpty }

    let again = await open(writer)
    #expect(again.writer.account == other.publicKey && again.pictures.toUpload == 1)
    await again.post()
    #expect(again.isPosted && backend.published.map(\.pubkey) == [other.publicKey])
    #expect(server.uploads.map(\.account) == [other.publicKey, other.publicKey])
    again.close()
  }

  /// Nothing goes out from another account than the one that was chosen without a word.
  @Test func anAccountThatCannotPostAnyMoreIsSaid() async throws {
    let (_, writer) = try await launched()
    var draft: ThreadDraft = "half a post"
    draft.account = other.publicKey
    try backend.base.texts.saveDraft(draft, at: .newPost, account: shown.publicKey)
    try backend.base.keys.remove(for: other.publicKey)
    let composer = await open(writer)
    #expect(composer.text == "half a post" && composer.writer === writer)
    #expect(composer.problem == .accountNotReady(instead: "Shown"))
    await composer.write(as: other.publicKey)
    #expect(composer.writer === writer && composer.problem == .accountNotReady(instead: "Shown"))
  }

  /// The first post of a thread is out from the other account, also when the app ended before the draft said so: the rest
  /// answers it, from that account and no other.
  @Test(arguments: [true, false])
  func theRestOfAThreadGoesOnFromItsAccount(isKnown: Bool) async throws {
    let first = other.sign(createdAt: 200, kind: 1, content: "one")
    backend.timelineStores[other.publicKey] = RecordingStore([first])
    let (_, writer) = try await launched()
    var draft: ThreadDraft = "one"
    draft.add(after: 0)
    draft[1].text = "two"
    if isKnown { draft.firstIsOut(as: first.id) } else { draft.signed = first.id }
    draft.account = other.publicKey
    try backend.base.texts.saveDraft(draft, at: .newPost, account: shown.publicKey)
    let composer = await open(writer)
    #expect(composer.thread.after == first.id && composer.thread.posts.map(\.text) == ["two"])
    #expect(!composer.canChangeAccount)
    await composer.write(as: shown.publicKey)
    await composer.post()
    #expect(composer.isPosted && backend.published.map(\.pubkey) == [other.publicKey])
    #expect(backend.published.first?.tags(named: "e").map(\.value) == [first.id.hex])
  }
}
