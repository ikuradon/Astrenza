import Compose
import HomeTimeline
import NostrKit
import NostrTestSupport
import Store
import SwiftUI
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Writing in the composer (docs/spec.md, "The composer"): names, hashtags and the content warning, in the text view that
/// is on the screen.
@MainActor @Suite(.hangCap, .serialized)
struct ComposerWritingTests {
  static let hanako = TestSigner(label: "composer-hanako")
  static let namesake = TestSigner(label: "composer-hanako-2")

  let composer = ComposerModelTests()

  func writer() async throws -> AccountWriter {
    let writer = try await composer.writer()
    composer.backend.timelineStore = FixtureEventStore([
      ComposerModelTests.post,
      Self.hanako.sign(createdAt: 1, kind: 0, content: #"{"name":"ハナコ"}"#),
      ComposerModelTests.signer.sign(createdAt: 2, kind: 1, tags: [["t", "写真"]], content: "#写真"),
    ])
    return writer
  }

  static func person(_ signer: TestSigner, _ name: String = "ハナコ") -> SearchPerson {
    SearchPerson(id: signer.publicKey, profile: HomeProfile(name: name, picture: nil), isFollowed: false)
  }

  /// The composer on the screen, its text view with the keyboard.
  func show(
    _ model: ComposerModel, clipboard: UIPasteboard = .withUniqueName()
  ) async throws -> (window: UIWindow, text: UITextView) {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: ComposerView(model: model, clipboard: clipboard))
    window.makeKeyAndVisible()
    // From then on the composer shows its posts there itself.
    await eventually { Self.textView(in: window)?.pasteDelegate is ComposerEditor }
    return (window, try #require(Self.textView(in: window)))
  }

  static func textView(in view: UIView) -> UITextView? {
    (view as? UITextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
  }

  /// Time for whatever the composer would do by itself.
  static func rest() async throws { try await Task.sleep(for: .milliseconds(400)) }

  // MARK: Japanese input

  /// While the keyboard converts, the text is the keyboard's: the search for a name goes on beside it, and nothing
  /// touches what is marked. A tap on somebody found takes the place of it.
  @Test func aConversionIsLeftAloneUntilSomebodyIsPicked() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("今日は👋＠")
    try await Self.rest()
    for marked in ["ｈ", "は", "はｎ", "はな", "はなこ"] {
      text.setMarkedText(marked, selectedRange: NSRange(location: marked.utf16.count, length: 0))
      try await Self.rest()
      let range = try #require(text.markedTextRange, "the conversion of \(marked) was ended")
      #expect(text.text(in: range) == marked)
      #expect(model.text == "今日は👋＠" + marked && text.text == model.text)
      #expect(model.word?.typed == marked)
    }
    let question = ComposerSuggestions.Question(model.word)
    await eventually { model.author.suggestions.found(for: question) != nil }
    #expect(text.markedTextRange != nil)

    model.pick(Self.person(Self.hanako))
    await eventually { text.text == "今日は👋@ハナコ " }
    #expect(text.markedTextRange == nil)
    await eventually { text.selectedRange == NSRange(location: ("今日は👋@ハナコ " as NSString).length, length: 0) }
    // The writing goes on there.
    text.deleteBackward()
    // The keyboard of the test's language answers a change later on, and would end what is marked by then.
    try await Self.rest()
    text.setMarkedText("さん", selectedRange: NSRange(location: 2, length: 0))
    try await Self.rest()
    #expect(text.markedTextRange != nil)
    text.unmarkText()
    text.insertText("と")
    await eventually { model.text == "今日は👋@ハナコさんと" }
    #expect(model.draft.mentioned == [Self.hanako.publicKey])
  }

  /// A clause converted in the middle of a text stays where it is, with the text after it.
  @Test func aConversionInTheMiddleOfATextIsLeftAlone() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("朝です。夜です。")
    text.selectedRange = NSRange(location: 4, length: 0)
    try await Self.rest()
    text.setMarkedText("ひる", selectedRange: NSRange(location: 2, length: 0))
    try await Self.rest()
    text.setMarkedText("昼", selectedRange: NSRange(location: 0, length: 1))
    try await Self.rest()
    #expect(text.markedTextRange != nil && model.text == "朝です。昼夜です。")
    text.unmarkText()
    text.selectedRange = NSRange(location: 5, length: 0)
    text.insertText("です。")
    await eventually { model.text == "朝です。昼です。夜です。" }
  }

  // MARK: At the cursor

  @Test func theSignsAndWhatIsPickedGoWhereTheCursorIs() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("これ 見て")
    text.selectedRange = NSRange(location: 2, length: 0)
    await eventually { model.selection != nil }
    try await Self.rest()
    model.begin(.hashtag)
    await eventually { text.text == "これ # 見て" }
    #expect(model.word == WordBeingWritten(in: model.text, at: model.text.index(model.text.startIndex, offsetBy: 4)))
    let question = ComposerSuggestions.Question(model.word)
    await eventually { model.author.suggestions.found(for: question) == .hashtags(["写真"]) }
    model.pick(hashtag: "写真")
    await eventually { text.text == "これ #写真 見て" }
    await eventually { text.selectedRange == NSRange(location: 7, length: 0) }
    // A sign put before what is selected leaves it there.
    text.selectedRange = NSRange(location: 7, length: 2)
    try await Self.rest()
    model.begin(.person)
    await eventually { text.text == "これ #写真 @見て" }
    #expect(model.word?.kind == .person && model.word?.typed == "")
    #expect(text.selectedRange == NSRange(location: 8, length: 0))
    // Like something typed.
    text.undoManager?.undo()
    #expect(model.text == "これ #写真 見て")
  }

  /// The styles are tried one after the other on what stays selected. What the post is found by stays as it was typed.
  @Test func theSelectedLettersTakeAStyleAndGiveItBack() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("写真 hello #tag you")
    #expect(model.letterSample == nil)
    text.selectedRange = NSRange(location: 3, length: 10)
    await eventually { model.letterSample == "hello" }
    model.write(in: .bold)
    await eventually { model.text == "写真 𝗵𝗲𝗹𝗹𝗼 #tag you" && text.text == model.text }
    await eventually { model.letterSample == "hello" }
    model.write(in: .monospace)
    await eventually { model.text == "写真 𝚑𝚎𝚕𝚕𝚘 #tag you" }
    await eventually { text.selectedRange == NSRange(location: 3, length: 15) }
    try await Self.rest()
    model.write(in: nil)
    await eventually { model.text == "写真 hello #tag you" }
    #expect(text.selectedRange == NSRange(location: 3, length: 10))
  }

  // MARK: The draft

  /// Off at each new post, and never lost with a draft: it would go out to everybody.
  @Test func aProtectedPostStaysSoAndTheNextOneIsNot() async throws {
    let writer = try await writer()
    let model = await composer.open(.newPost, writer)
    #expect(!model.isProtected)
    model.isProtected = true
    model.keepDraft()
    #expect(await !composer.open(.newPost, writer).isProtected, "nothing was written")
    model.text = "for my own relays"
    model.keepDraft()
    let again = await composer.open(.newPost, writer)
    #expect(again.isProtected)
    // The rest of a thread is as protected as what it goes on from.
    again.addPost()
    again.text = "and more"
    await again.post()
    let posts = await composer.sync.published
    #expect(posts.count == 2 && posts.allSatisfy { $0.tags.filter { $0 == ["-"] }.count == 1 })
    #expect(await !composer.open(.newPost, writer).isProtected)
  }

  @Test func namesAndTheWarningAreKeptAndPosted() async throws {
    let writer = try await writer()
    let model = await composer.open(.newPost, writer)
    model.text = "@"
    model.pick(Self.person(Self.hanako))
    model.text += "と@"
    model.pick(Self.person(Self.namesake))
    model.isCovered = true
    model.warning = "話の終わり"
    model.keepDraft()

    let again = await composer.open(.newPost, writer)
    #expect(again.draft == model.draft && again.isCovered && again.warning == "話の終わり")
    #expect(again.draft.mentioned == [Self.hanako.publicKey, Self.namesake.publicKey])
    await again.post()
    let post = try #require(await composer.sync.published.first)
    #expect(post.tags(named: "p").compactMap(\.value) == again.draft.mentioned.map(\.hex))
    #expect(!post.content.contains("ハナコ") && post.content.contains("nostr:nprofile1"))
    #expect(post.contentWarning?.reason == "話の終わり")
    #expect(await composer.open(.newPost, writer).draft == PostDraft())
  }

  /// Without its warning a picture that is still a draft would go out uncovered.
  @Test func aCoveredPictureStaysCovered() async throws {
    let writer = try await writer()
    let model = await composer.open(.newPost, writer)
    model.isCovered = true
    model.keepDraft()
    #expect(await !composer.open(.newPost, writer).isCovered, "nothing was written")
    await model.addPictures(ComposerPicturesTests.picks(1))
    model.keepDraft()
    let again = await composer.open(.newPost, writer)
    #expect(again.pictures.items.count == 1 && again.isCovered)
  }

  /// "Mention" on a profile goes on with the draft there is, and a look at the composer changes nothing of it.
  @Test func somebodyIsMentionedInTheDraftThereIs() async throws {
    let writer = try await writer()
    writer.saveDraft("half a thought", at: .newPost)
    let person = ComposedPerson(key: Self.hanako.publicKey, name: "ハナコ")
    let model = ComposerModel(writer: writer, place: .newPost, mentioning: person)
    await model.open()
    #expect(model.text == "half a thought @ハナコ ")
    model.keepDraft()
    #expect(await writer.draft(at: .newPost) == "half a thought")
    model.text += "hi"
    model.keepDraft()
    #expect(await writer.draft(at: .newPost).posts[0].mentioned == [Self.hanako.publicKey])
  }
}
