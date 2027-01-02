import Compose
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import SyncCore
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Whom a post tells, and what of it was recognised (docs/spec.md, "The composer").
@MainActor @Suite(.hangCap, .serialized)
struct ComposerPeopleTests {
  private nonisolated static let ann = TestSigner(label: "composer-people-ann")
  private nonisolated static let ben = TestSigner(label: "composer-people-ben")
  /// Ann's, and it tells Ben.
  private nonisolated static let post = ann.sign(
    createdAt: 100, kind: 1, tags: [["p", ben.publicKey.hex]], content: "a post for Ben")

  private let writing = ComposerWritingTests()
  private var composer: ComposerModelTests { writing.composer }

  private func writer() async throws -> AccountWriter {
    let writer = try await composer.writer()
    composer.backend.timelineStore = FixtureEventStore([
      Self.post, Self.ann.sign(createdAt: 1, kind: 0, content: #"{"name":"Ann"}"#),
    ])
    return writer
  }

  private func open(_ place: DraftPlace, _ writer: AccountWriter) async -> ComposerModel {
    let model = await composer.open(place, writer)
    await model.readSubject()
    await model.readProfiles(of: model.reach?.people ?? [])
    return model
  }

  private static func told(_ event: Event) -> [String?] { event.tags(named: "p").map(\.value) }

  /// The person who is answered can be left out as well, and it stays an answer. The next post of the thread has a choice
  /// of its own, and tells whom the one before it told.
  @Test func anUntickedPersonIsNotToldAndTheDraftKnows() async throws {
    let writer = try await writer()
    let (ann, ben) = (Self.ann.publicKey, Self.ben.publicKey)
    let place = DraftPlace.reply(to: Self.post.id)
    let model = await open(place, writer)
    #expect(model.reach?.told == [ann, ben])
    #expect(model.name(of: ann) == "Ann" && model.name(of: ben) == HomeKeyLabel.short(ben))
    model.text = "no hurry"
    #expect(model.answeredUntold == nil, "she is the first the line names")
    model.tell(ann, false)
    #expect(model.answeredUntold == ann)
    model.addPost()
    #expect(model.reach?.people == [ben], "whom the post before it does not tell")
    model.text = "@"
    model.pick(ComposerWritingTests.person(Self.ann, "Ann"))
    #expect(model.reach?.told == [ann, ben])
    model.tell(ben, false)
    model.keepDraft()

    let again = await open(place, writer)
    #expect(again.thread == model.thread && again.reach?.told == [ann])
    again.show(0)
    #expect(again.reach?.people == [ann, ben] && again.reach?.told == [ben])
    await again.post()
    let sent = await composer.sync.published
    #expect(sent.map(Self.told) == [[ben.hex], [ann.hex]])
    #expect(sent.first?.tags(named: "e").map(\.value) == [Self.post.id.hex])
    #expect(sent.last?.content.contains("nostr:nprofile1") == true)
  }

  /// Nobody is told of an answer of their own, and the line still says whom it answers.
  @Test func anAnswerBelowOnesOwnNamesOneself() async throws {
    let me = ComposerModelTests.signer
    let own = me.sign(
      createdAt: 200, kind: 1, tags: [["e", Self.post.id.hex, "", "root"], ["p", Self.ben.publicKey.hex]],
      content: "an answer")
    let writer = try await writer()
    composer.backend.timelineStore = FixtureEventStore([Self.post, own])
    let model = await open(.reply(to: own.id), writer)
    #expect(model.answeredUntold == me.publicKey)
    #expect(model.reach?.told == [Self.ben.publicKey])
    await model.readProfiles(of: [me.publicKey])
    #expect(model.name(of: me.publicKey) == HomeKeyLabel.short(me.publicKey))
  }

  /// Nor does the post go to the relays the person reads.
  @Test(arguments: [DraftPlace.newPost, .reply(to: post.id), .quote(of: post.id)])
  func whoeverIsNotToldIsNoRecipient(_ place: DraftPlace) async throws {
    func list(_ signer: TestSigner, _ relay: String, _ marker: String) -> Event {
      signer.sign(createdAt: 1, kind: 10_002, tags: [["r", relay, marker]], content: "")
    }
    let lists = [
      list(ComposerModelTests.signer, "wss://own.example.com", "write"),
      list(Self.ann, "wss://ann.example.com", "read"), list(Self.ben, "wss://ben.example.com", "read"),
    ]
    let writer = try await writer()
    for tellsAnn in [true, false] {
      let model = await open(place, writer)
      model.text = "@"
      model.pick(ComposerWritingTests.person(Self.ann, "Ann"))
      model.text += "and @"
      model.pick(ComposerWritingTests.person(Self.ben, "Ben"))
      model.tell(Self.ann.publicKey, tellsAnn)
      await model.post()
    }
    let sent = await composer.sync.published.map { PublishPlanner.relays(for: $0, lists: lists).map(\.string) }
    let (own, ann, ben) = ("wss://own.example.com", "wss://ann.example.com", "wss://ben.example.com")
    #expect(sent.map(Set.init) == [[own, ann, ben], [own, ben]])
  }

  /// "Notify the person you quote" switched off is where a new quote begins: a tick or the picked name tells them after
  /// all, and a draft keeps what it has.
  @Test func aNewQuoteTellsNobodyWhenTheSettingSaysSo() async throws {
    let writer = try await writer()
    let ann = Self.ann.publicKey
    let place = DraftPlace.quote(of: Self.post.id)
    func quote() async -> ComposerModel {
      let model = ComposerModel(writer: writer, place: place)
      model.tellsQuoted = false
      await model.open()
      await model.readSubject()
      return model
    }
    let model = await quote()
    #expect(model.reach?.people == [ann] && model.reach?.told.isEmpty == true)
    model.text = "worth a read"
    model.tell(ann, true)
    model.keepDraft()
    let draft = await quote()
    #expect(draft.text == "worth a read" && draft.reach?.told == [ann])
    draft.tell(ann, false)
    await draft.post()
    let sent = try #require(await composer.sync.published.last)
    #expect(Self.told(sent).isEmpty && sent.tags(named: "q").first?[3] == ann.hex)

    let next = await quote()
    next.text = "@"
    next.pick(ComposerWritingTests.person(Self.ann, "Ann"))
    #expect(next.reach?.told == [ann])
  }

  /// The name the user gave somebody finds them and stands in the line and over the answer. What is written and sent
  /// holds the one everybody knows.
  @Test func theNameTheUserGaveSomebodyIsNeverWritten() async throws {
    let (writer, ann) = (try await writer(), Self.ann.publicKey)
    await writer.petnames.load()
    #expect(writer.petnames.give("Captain", to: ann))
    let model = await open(.reply(to: Self.post.id), writer)
    await model.readSurroundings()
    #expect(model.name(of: ann) == "Captain")
    guard case .post(let answered) = model.subject else {
      Issue.record("the post is not shown")
      return
    }
    #expect(answered.profile?.name == "Captain")
    model.text = "thanks @cap"
    let question = ComposerSuggestions.Question(model.word)
    await model.author.suggestions.look(for: question)
    guard case .people(let found)? = model.author.suggestions.found(for: question), let first = found.first else {
      Issue.record("nobody is found by the name")
      return
    }
    #expect(first.profile.name == "Captain")
    model.pick(first)
    #expect(model.text == "thanks @Ann " && model.draft.mentions.map(\.name) == ["Ann"])
    await model.post()
    let sent = try #require(await composer.sync.published.first)
    #expect(Self.told(sent) == [ann.hex, Self.ben.publicKey.hex] && !sent.rawJSONString.contains("Captain"))

    let card = PersonMenu.card(of: PressedPerson(key: ann, profile: first.profile), writer: writer) { _ in }
    let mention = try #require(card.joined().first { $0.symbol == "at" })
    mention.perform()
    #expect(writer.composing?.person == ComposedPerson(key: ann, name: "Ann"))
  }

  /// The line comes in the middle of a conversion: what is marked stays marked, and the line of the cursor where it is.
  @Test func theLineComesWithoutMovingWhatIsWritten() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await writing.show(model)
    defer { window.isHidden = true }
    text.insertText("今日は #")
    try await ComposerWritingTests.rest()
    func cursor() throws -> CGFloat {
      let place = try #require(text.selectedTextRange)
      return text.convert(text.caretRect(for: place.end), to: nil).minY
    }
    let (before, room) = (try cursor(), text.bounds.height)
    // A keyboard that has only just started answers what was typed late, and takes what is marked by then with it.
    for _ in 0..<10 where text.markedTextRange == nil {
      text.setMarkedText("し", selectedRange: NSRange(location: 1, length: 0))
      try await ComposerWritingTests.rest()
    }
    for marked in ["しゃ", "しゃし", "しゃしん"] {
      text.setMarkedText(marked, selectedRange: NSRange(location: marked.utf16.count, length: 0))
      try await ComposerWritingTests.rest()
      #expect(model.reach?.hashtags == [marked])
      let range = try #require(text.markedTextRange, "the conversion of \(marked) was ended")
      #expect(text.text(in: range) == marked)
      #expect(try cursor() == before)
    }
    #expect(text.bounds.height == room - ComposerPeopleLine.height, "the line is not there")
  }
}
