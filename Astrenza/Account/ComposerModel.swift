import HomeTimeline
import NostrKit
import Observation
import Store
import StoreCore

/// What the composer holds (docs/spec.md, W1, W2, W7 and W8): the text, kept as the draft of its place until it is posted,
/// and what is shown beside it.
@MainActor @Observable
final class ComposerModel {
  /// The post a reply answers or a quote shows, as far as the device has it.
  enum Subject: Equatable {
    case loading
    case post(HomePost)
    case missing
  }

  let place: DraftPlace
  var text = "" {
    didSet { if text != oldValue { problem = nil } }
  }
  private(set) var isPosting = false
  /// The text was posted: the composer closes, and nothing of it is posted or kept again.
  private(set) var isPosted = false
  /// Why the last try did not post the text.
  private(set) var problem: WriteProblem?
  private(set) var profile: HomeProfile?
  private(set) var subject = Subject.loading
  @ObservationIgnored let writer: AccountWriter
  /// The draft as it is stored; nil until it was read, so that nothing overwrites one that was not shown yet.
  @ObservationIgnored private var kept: String?

  init(writer: AccountWriter, place: DraftPlace) {
    self.writer = writer
    self.place = place
  }

  var canPost: Bool { !isPosting && !isPosted && !text.allSatisfy(\.isWhitespace) }

  /// Brings back the draft of the place.
  func open() {
    guard kept == nil else { return }
    let draft = writer.draft(at: place)
    kept = draft
    text = draft
  }

  /// Keeps the text as the draft of its place; blank space alone is none.
  func keepDraft() {
    let draft = text.allSatisfy(\.isWhitespace) ? "" : text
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
    do {
      switch place {
      case .newPost: try await writer.post(text)
      case .reply(let post): try await writer.reply(text, to: post)
      case .quote(let post): try await writer.quote(text, of: post)
      }
    } catch {
      problem = error
      return
    }
    isPosted = true
    writer.saveDraft("", at: place)
  }

  // MARK: - What is shown beside the text

  /// Reads the account's profile and the answered or quoted post from the store.
  func readSurroundings() async {
    let account = writer.account
    profile = await writer.read { try Self.profile(of: account, in: $0) }
    let id: EventID
    switch place {
    case .newPost: return
    case .reply(let post), .quote(let post): id = post
    }
    subject = await writer.read { try Self.post(id, in: $0) }.map(Subject.post) ?? .missing
  }

  nonisolated private static func post(_ id: EventID, in store: any EventStore) throws -> HomePost? {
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
