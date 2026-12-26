import Compose
import Foundation
import HomeTimeline
import NostrKit
import Pictures
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Astrenza

/// Custom emoji, a thread's posts and pasted pictures in the text view that is on the screen.
extension ComposerWritingTests {
  private static let cat = "https://media.example.com/cat.png"

  /// The account has two emoji of its own. One is picked for the word being written, one goes where the cursor is, and one
  /// is typed: the post says where the picture of each is.
  @Test func customEmojiGoWhereTheCursorIsAndIntoThePost() async throws {
    let writer = try await writer()
    composer.backend.timelineStore = FixtureEventStore([
      ComposerModelTests.signer.sign(
        createdAt: 5, kind: EmojiLists.listKind,
        tags: [["emoji", "cat", Self.cat], ["emoji", "wave", "https://media.example.com/wave.png"]], content: "")
    ])
    let model = ComposerModel(writer: writer, place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("見て:ca 。")
    text.selectedRange = NSRange(location: 5, length: 0)
    await eventually { model.word?.kind == .emoji }
    let question = ComposerSuggestions.Question(model.word)
    await eventually { model.suggestions.found(for: question) != nil }
    guard case .emoji(let found) = model.suggestions.found(for: question) else {
      Issue.record("no emoji were found")
      return
    }
    #expect(found.first?.custom?.imageURL == Self.cat)
    model.pick(try #require(found.first))
    await eventually { text.text == "見て:cat: 。" }
    #expect(text.selectedRange == NSRange(location: 7, length: 0))
    model.insert(.heart)
    await eventually { text.text == "見て:cat:❤️ 。" }
    text.selectedRange = NSRange(location: (text.text as NSString).length, length: 0)
    text.insertText(" :wave: :none:")
    await eventually { model.text.hasSuffix(":none:") }
    await model.post()
    let post = try #require(await composer.sync.published.first)
    #expect(post.content == "見て:cat:❤️ 。 :wave: :none:")
    #expect(post.customEmojiByShortcode.keys.sorted() == ["cat", "wave"])
    #expect(post.customEmojiByShortcode["cat"]?.imageURL == Self.cat)
  }

  /// One text view shows one post of the thread after the other, and each keeps its own text.
  @Test func undoingInOnePostLeavesTheOthersAlone() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("the first post")
    await eventually { model.text == "the first post" }
    model.addPost()
    await eventually { text.text.isEmpty }
    try await Self.rest()
    text.undoManager?.undo()
    try await Self.rest()
    #expect(model.thread.posts.map(\.text) == ["the first post", ""])
    text.insertText("the second")
    await eventually { model.text == "the second" }
    model.show(0)
    await eventually { text.text == "the first post" }
    #expect(model.thread.posts.map(\.text) == ["the first post", "the second"])
  }

  /// The post that did not go out is the one on the screen, where the keyboard was gone while it was tried.
  @Test func theRestOfAThreadIsWhatTheEditorShows() async throws {
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    text.insertText("one")
    await eventually { model.text == "one" }
    model.addPost()
    await eventually { text.text.isEmpty }
    text.insertText("two")
    await eventually { model.text == "two" }
    model.addPost()
    await eventually { text.text.isEmpty }
    text.insertText("three")
    await eventually { model.text == "three" }
    await composer.sync.failPublishing(with: .noWriteRelays, after: 1)
    await model.post()
    #expect(model.problem == .threadStopped(sent: 1, .noWriteRelays))
    await eventually { text.text == "two" }
    #expect(model.thread.posts.map(\.text) == ["two", "three"])
  }

  /// A copied picture becomes one of the post, without what its file says of the place; a copied text stays a text.
  @Test func aPastedPictureIsAPictureOfThePost() async throws {
    composer.backend.pictures.savePictureServer("pictures.example.com", of: ComposerModelTests.signer.publicKey)
    let model = ComposerModel(writer: try await writer(), place: .newPost)
    let (window, text) = try await show(model)
    defer { window.isHidden = true }
    await eventually { text.pasteDelegate is ComposerEditor }
    let photo = try #require(FixturePictures.photo(1))
    let copied = NSItemProvider()
    copied.registerDataRepresentation(for: .jpeg, visibility: .all) { done in
      done(photo, nil)
      return nil
    }
    #expect(text.canPaste([copied]))
    text.paste(itemProviders: [copied])
    await eventually { model.pictures.items.count == 1 }
    #expect(model.text.isEmpty)
    let picture = try #require(model.pictures.items.first)
    #expect(picture.sha256 == (try FixturePictures.pick(1).get().sha256))
    text.paste(itemProviders: [NSItemProvider(object: "hello" as NSString)])
    await eventually { model.text == "hello" }
    #expect(model.pictures.items.count == 1)
  }

  /// A picture from the Files app is read and stays where it is: only the system's picker hands over copies.
  @Test func aFileThatWasPickedStays() async throws {
    let file = URL.temporaryDirectory.appending(path: "composer-\(UUID().uuidString).jpg")
    try #require(FixturePictures.photo(2)).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let picture = try await ComposerPictureSource.file(file)().get()
    #expect(picture.sha256 == (try FixturePictures.pick(2).get().sha256))
    #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
  }
}
