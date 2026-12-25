import Compose
import HomeTimeline
import NostrKit
import Observation
import Store
import StoreCore
import SwiftUI
import TimelineSources

/// What the composer holds (docs/spec.md, W1, W2, W7 and W8): the text and the pictures, kept as the draft of their place
/// until they are posted, and what is shown beside them.
@MainActor @Observable
final class ComposerModel {
  /// The post a reply answers or a quote shows, as far as the device has it.
  enum Subject: Equatable {
    case loading
    case post(HomePost)
    case missing
  }

  let place: DraftPlace
  /// The text, whom its names stand for, and the content warning.
  private(set) var draft = PostDraft() {
    didSet { if draft != oldValue { problem = nil } }
  }
  /// Where the text goes on, as the editor says; nil: at its end. The app never sets it otherwise (decision 0013).
  var selection: TextSelection?
  private(set) var isPosting = false
  /// The text was posted: the composer closes, and nothing of it is posted or kept again.
  private(set) var isPosted = false
  /// Why the last try did not post the text.
  private(set) var problem: WriteProblem?
  private(set) var profile: HomeProfile?
  private(set) var subject = Subject.loading
  @ObservationIgnored let writer: AccountWriter
  let pictures: ComposerPictures
  let suggestions: ComposerSuggestions
  /// The draft as it is stored; nil until it was read, so that nothing overwrites one that was not shown yet.
  @ObservationIgnored private var kept: PostDraft?
  /// Whom the composer was opened for.
  @ObservationIgnored private let person: ComposedPerson?
  /// The reason of a warning that was taken away, should it come back.
  @ObservationIgnored private var reason = ""

  init(writer: AccountWriter, place: DraftPlace, mentioning person: ComposedPerson? = nil) {
    self.writer = writer
    self.place = place
    self.person = person
    pictures = ComposerPictures(writer: writer, place: place)
    suggestions = ComposerSuggestions(writer: writer)
  }

  var text: String {
    get { draft.text }
    set { draft.text = newValue }
  }

  /// A picture alone is a post too.
  var canPost: Bool {
    !isPosting && !isPosted && pictures.adding == 0
      && (!text.allSatisfy(\.isWhitespace) || !pictures.items.isEmpty)
  }

  var length: PostDraft.Length {
    var addresses = pictures.items.count
    if case .quote = place { addresses += 1 }
    return draft.length(withAddresses: addresses)
  }

  /// Brings back the draft of the place.
  func open() {
    guard kept == nil else { return }
    pictures.open()
    draft = writer.draft(at: place)
    reason = draft.contentWarning ?? ""
    if let person, !draft.mentioned.contains(person.key) {
      let sign = text.last?.isWhitespace == false ? " @" : "@"
      text += sign + draft.mention(person, shortKey: HomeKeyLabel.short(person.key)) + " "
    }
    // The person alone is nothing written: it is kept once there is more.
    kept = toKeep
  }

  /// Pictures are kept with the draft at once.
  func addPictures(_ picks: [ComposerPictures.Pick]) async {
    problem = nil
    if let refused = await pictures.add(picks) { problem = refused }
  }

  /// What stays when the composer closes. Blank space alone is nothing, and a warning is something as long as it says
  /// why or covers a picture: that one must not be posted without it later.
  var toKeep: PostDraft {
    guard text.allSatisfy(\.isWhitespace) else { return draft }
    guard let warning = draft.contentWarning, !warning.isEmpty || !pictures.items.isEmpty else { return PostDraft() }
    return PostDraft(contentWarning: warning)
  }

  func keepDraft() {
    let draft = toKeep
    guard let kept, kept != draft, !isPosted else { return }
    writer.saveDraft(draft, at: place)
    self.kept = draft
  }

  func post() async {
    guard canPost else { return }
    isPosting = true
    defer { isPosting = false }
    problem = nil
    // The app may end before the post is stored.
    keepDraft()
    let warning = draft.contentWarning
    let text = await writer.written(draft)
    do {
      guard let uploaded = try await pictures.upload(for: text, warning: warning) else { return }
      switch place {
      case .newPost: try await writer.post(text, pictures: uploaded, warning: warning)
      case .reply(let post): try await writer.reply(text, pictures: uploaded, warning: warning, to: post)
      case .quote(let post): try await writer.quote(text, pictures: uploaded, warning: warning, of: post)
      }
    } catch {
      problem = error
      return
    }
    isPosted = true
    writer.saveDraft(PostDraft(), at: place)
    await pictures.posted()
  }

  // MARK: - The content warning

  /// The post is covered until its reader wants to see it.
  var isCovered: Bool {
    get { draft.contentWarning != nil }
    set { draft.contentWarning = newValue ? reason : nil }
  }

  /// Why; it may be left empty.
  var warning: String {
    get { reason }
    set {
      reason = newValue
      if isCovered { draft.contentWarning = newValue }
    }
  }

  // MARK: - What is shown beside the text

  /// Reads the account's profile and the answered or quoted post from the store, once: an account without a stored
  /// profile has an empty one from here on.
  func readSurroundings() async {
    let account = writer.account
    profile =
      await writer.read { try Self.profile(of: account, in: $0) } ?? HomeProfile(name: nil, picture: nil)
    let id: EventID
    switch place {
    case .newPost: return
    case .reply(let post), .quote(let post): id = post
    }
    let post = await writer.read { try Self.post(id, in: $0) } ?? writer.lent[id]?.post
    subject = post.map(Subject.post) ?? .missing
  }

  nonisolated static func post(_ id: EventID, in store: any EventStore) throws -> HomePost? {
    guard var post = try store.event(id: id).flatMap(HomePost.init(event:)) else { return nil }
    post.profile = try profile(of: post.author, in: store)
    for person in post.mentions { post.mentionNames[person] = try profile(of: person, in: store)?.name }
    return post
  }

  nonisolated private static func profile(of author: PublicKey, in store: any EventStore) throws -> HomeProfile? {
    guard let event = try store.events(matching: Filter(authors: [author], kinds: [0], limit: 1)).first,
      let metadata = ProfileMetadata(event: event)
    else { return nil }
    return HomeProfile(metadata, emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
  }
}

/// Writing at the cursor (docs/spec.md, "The composer"). Nothing but a tap changes the text here: while a word is being
/// converted from kana, a change by the app would break the keyboard's own.
extension ComposerModel {
  /// The name or the hashtag being written; nil also while something is selected.
  var word: WordBeingWritten? {
    guard let cursor = selected, cursor.isEmpty else { return nil }
    return WordBeingWritten(in: text, at: cursor.upperBound)
  }

  /// Nil for more than one selection, and for one that is not of this text any more.
  private var selected: Range<String.Index>? {
    guard let selection else { return text.endIndex..<text.endIndex }
    guard case .selection(let range) = selection.indices, range.upperBound <= text.endIndex else { return nil }
    return range
  }

  /// Puts the sign a name or a hashtag begins with where the cursor is, before what is selected.
  func begin(_ kind: WordBeingWritten.Kind) {
    ComposerTextEdit.endConversion()
    let place = selected?.lowerBound ?? text.endIndex
    let space = WordBeingWritten.needsSpace(for: kind, after: text[..<place].last) ? " " : ""
    put(space + (kind == .person ? "@" : "#"), in: place..<place)
  }

  func pick(_ person: SearchPerson) {
    ComposerTextEdit.endConversion()
    guard let word, word.kind == .person else { return }
    let person = ComposedPerson(key: person.id, name: person.profile.name)
    finish(word, as: "@" + draft.mention(person, shortKey: HomeKeyLabel.short(person.key)))
  }

  func pick(hashtag: String) {
    ComposerTextEdit.endConversion()
    guard let word, word.kind == .hashtag else { return }
    finish(word, as: "#" + hashtag)
  }

  /// With a space after it, where the writing goes on.
  private func finish(_ word: WordBeingWritten, as name: String) {
    let hasSpace = text[word.range.upperBound...].first == " "
    let end = hasSpace ? text.index(after: word.range.upperBound) : word.range.upperBound
    put(name + " ", in: word.range.lowerBound..<end)
  }

  private func put(_ new: String, in range: Range<String.Index>) {
    var changed = text
    changed.replaceSubrange(range, with: new)
    ComposerTextEdit.replace(range, in: text, with: new)
    guard text != changed else { return }
    // Without the keyboard: the cursor goes to the end.
    text = changed
    selection = nil
  }
}

extension PostDraft {
  fileprivate mutating func mention(_ person: ComposedPerson, shortKey: String) -> String {
    mention(person.key, named: person.name, shortKey: shortKey)
  }
}
