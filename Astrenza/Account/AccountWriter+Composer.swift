import Compose
import ContentParser
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import RelayCore
import Store

/// What the composer writes: a new post, a reply to one, or a quote of one.
struct ComposerRequest: Identifiable, Hashable {
  let place: DraftPlace
  /// Whom it begins with.
  var person: ComposedPerson?
  /// Where it picks pictures from at once.
  var source: ComposerPictureSource?
  var id: DraftPlace { place }
}

/// Somebody to mention, and the name shown for them; nil: they have none.
struct ComposedPerson: Hashable {
  let key: PublicKey
  let name: String?
}

/// The texts of the account (docs/spec.md, "Posting"), and the drafts of them.
extension AccountWriter {
  /// Opens the composer, or says why the account cannot write.
  func compose(
    at place: DraftPlace, mentioning person: ComposedPerson? = nil, from source: ComposerPictureSource? = nil
  ) {
    guard canWrite else {
      problem = .readOnly
      return
    }
    composing = ComposerRequest(place: place, person: person, source: source)
  }

  /// Opens the composer for an answer to `post`. Before anything is written it says that a picture post or a comment
  /// takes none yet: NIP-22 has its own kind for those.
  func answer(_ post: HomePost) {
    guard !canWrite || post.kind == 1 else {
      problem = .refused(.unsupportedKind(post.kind))
      return
    }
    compose(at: .reply(to: post.id))
  }

  /// What the first post of a draft is. `last`: the post of its thread that went out before it.
  func kind(at place: DraftPlace, after last: EventID?) async throws(WriteProblem) -> PostKind {
    if let last { return await kind(after: try await stored(last)) }
    switch place {
    case .newPost, .another: return .alone
    case .reply(let post):
      let answered = try await stored(post)
      return .reply(to: answered, seenOn: await relayHint(for: answered.pubkey))
    case .quote(let post):
      let quoted = try await stored(post)
      return .quote(of: quoted, seenOn: await relayHint(for: quoted.pubkey))
    }
  }

  /// What the next post of a thread is.
  func kind(after last: Event) async -> PostKind { .reply(to: last, seenOn: await relayHint(for: last.pubkey)) }

  /// Whether a post of a thread cannot be answered any more. The store keeps one that its author deleted (decision 0002).
  func isGone(_ post: EventID) async -> Bool {
    await read { store in
      guard let event = try store.event(id: post) else { return true }
      let deletions = Filter(authors: [event.pubkey], kinds: [5], tagValues: ["e": [post.hex]], limit: 1)
      return try !store.events(matching: deletions).isEmpty
    } ?? false
  }

  /// `willSend` hears what the post was signed as before anything has it, and may still stop it.
  @discardableResult func send(
    _ post: FinishedPost, as kind: PostKind, willSend: (EventID) async throws(WriteProblem) -> Void = { _ in }
  ) async throws(WriteProblem) -> Event {
    let sent = try await taps.carryOut { () async throws(WriteProblem) in
      try await publish(willSend: willSend) { [account] createdAt throws(ComposeRefusal) in
        try kind.draft(of: post, by: account, createdAt: createdAt)
      }
    }
    guard let sent else { throw .notSigned }
    return sent
  }

  /// The draft as it is posted: each person in it with a relay their posts are found on, and what its shortcodes stand
  /// for. One that was typed and not picked counts when it is one of the account's own, or the picture of somebody this
  /// device has one of; whose picture was picked may have another one by now.
  func finished(_ draft: PostDraft) async -> FinishedPost {
    var relays: [PublicKey: RelayURL] = [:]
    for person in draft.mentioned { relays[person] = await relayHint(for: person) }
    var own: [CustomEmoji] = []
    if draft.text.contains(":") {
      await emoji.readLists()
      own = emoji.lists.sections.flatMap(\.emoji).compactMap(\.custom)
    }
    let text = draft.written(seenOn: relays)
    return FinishedPost(
      text: text, emoji: await faces(in: text) + draft.emoji + own, warning: draft.contentWarning,
      notTold: draft.notTold, isProtected: draft.isProtected,
      client: AppPreferences.shared.namesApp ? AppMetadata.displayName : nil)
  }

  /// The pictures that people in `text` have by now, of those this device knows.
  func faces(in text: String) async -> [CustomEmoji] {
    Array(await emoji.pictures(of: Array(CustomEmoji.people(in: text).prefix(Self.mostPictures))).values)
  }

  /// As many different emoji as a text has (`ContentLimits.emojiDistinct`).
  private static let mostPictures = 20

  func draft(at place: DraftPlace) async -> ThreadDraft { await drafts.draft(at: place) }

  /// An empty one removes the draft. Private keys are left out of it: they never go into the store.
  func saveDraft(_ draft: ThreadDraft, at place: DraftPlace) {
    let kept = draft.compactMap { post in
      var post = post
      post.text = DraftTags.withoutPrivateKeys(post.text)
      post.contentWarning = post.contentWarning.map(DraftTags.withoutPrivateKeys)
      return post
    }
    hasSavedDrafts = true
    drafts.save(kept, at: place)
  }

  /// With its pictures.
  func removeDraft(at place: DraftPlace) {
    drafts.save(ThreadDraft(), at: place)
    try? pictures().files.removeAll(at: place)
  }

  /// The new post that is written stays as a draft of its own, and the next one begins empty. False: there is no room for
  /// that, and it is where it was.
  func putNewPostAside() async -> Bool {
    let draft = await drafts.draft(at: .newPost)
    guard let files = try? pictures().files else { return false }
    guard !draft.isEmpty || !files.pictures(at: .newPost).isEmpty else { return true }
    let aside = DraftPlace.another(UUID())
    drafts.save(draft, at: aside)
    // Before it is gone from where it was: when the app ends in between it is there twice, and never nowhere.
    guard await drafts.isWritten(at: aside), (try? files.move(from: .newPost, to: aside)) != nil else {
      drafts.save(ThreadDraft(), at: aside)
      return false
    }
    drafts.save(ThreadDraft(), at: .newPost)
    return true
  }
}

/// A post as it goes out.
struct FinishedPost {
  var text: String
  var pictures: [UploadedPicture] = []
  /// What the shortcodes in the text stand for, the first of each.
  var emoji: [CustomEmoji] = []
  /// It is covered for this reason, which may be empty.
  var warning: String?
  /// People it names, or whose conversation it is part of, and does not tell.
  var notTold: Set<PublicKey> = []
  /// It goes to the account's own relays alone (NIP-70).
  var isProtected = false
  /// The app it says it was written with; nil: it says nothing of it.
  var client: String?
}

/// Whether a post stands alone, answers one or quotes one, which can be found on that relay.
enum PostKind {
  case alone
  case reply(to: Event, seenOn: RelayURL?)
  case quote(of: Event, seenOn: RelayURL?)

  func draft(of post: FinishedPost, by account: PublicKey, createdAt: Int64) throws(ComposeRefusal) -> EventDraft {
    var draft = try open(post, by: account, createdAt: createdAt)
    if post.isProtected { draft = draft.protected }
    return post.client.map(draft.naming) ?? draft
  }

  private func open(_ post: FinishedPost, by account: PublicKey, createdAt: Int64) throws(ComposeRefusal) -> EventDraft
  {
    switch self {
    case .alone:
      try .note(
        post.text, pictures: post.pictures, emoji: post.emoji, warning: post.warning,
        notTold: post.notTold.union([account]), createdAt: createdAt)
    case .reply(let answered, let relay):
      try .reply(
        post.text, pictures: post.pictures, emoji: post.emoji, warning: post.warning, notTold: post.notTold,
        to: answered, seenOn: relay, by: account, createdAt: createdAt)
    case .quote(let quoted, let relay):
      try .quote(
        post.text, pictures: post.pictures, emoji: post.emoji, warning: post.warning, notTold: post.notTold,
        of: quoted, seenOn: relay, by: account, createdAt: createdAt)
    }
  }
}
