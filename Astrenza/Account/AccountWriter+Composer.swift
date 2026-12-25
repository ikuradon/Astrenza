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
  func compose(at place: DraftPlace, mentioning person: ComposedPerson? = nil) {
    guard canWrite else {
      problem = .readOnly
      return
    }
    composing = ComposerRequest(place: place, person: person)
  }

  /// What the first post of a draft is. `last`: the post of its thread that went out before it. When that is gone, as
  /// after it was deleted, the rest stands where the thread did.
  func kind(at place: DraftPlace, after last: EventID?) async throws(WriteProblem) -> PostKind {
    if let last, let event = try? await stored(last) { return await kind(after: event) }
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

  /// `willSend` hears what the post was signed as before anything has it.
  @discardableResult func send(
    _ post: FinishedPost, as kind: PostKind, willSend: (EventID) async -> Void = { _ in }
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
  /// for. One that was typed and not picked counts when it is one of the account's own.
  func finished(_ draft: PostDraft) async -> FinishedPost {
    var relays: [PublicKey: RelayURL] = [:]
    for person in draft.mentioned { relays[person] = await relayHint(for: person) }
    var own: [CustomEmoji] = []
    if draft.text.contains(":") {
      await emoji.readLists()
      own = emoji.lists.sections.flatMap(\.emoji).compactMap(\.custom)
    }
    return FinishedPost(
      text: draft.written(seenOn: relays), emoji: draft.emoji + own, warning: draft.contentWarning)
  }

  func draft(at place: DraftPlace) async -> ThreadDraft { await drafts.draft(at: place) }

  /// An empty one removes the draft. Private keys are left out of it: they never go into the store.
  func saveDraft(_ draft: ThreadDraft, at place: DraftPlace) {
    let kept = draft.compactMap { post in
      var post = post
      post.text = DraftTags.withoutPrivateKeys(post.text)
      post.contentWarning = post.contentWarning.map(DraftTags.withoutPrivateKeys)
      return post
    }
    drafts.save(kept, at: place)
  }

  /// With its pictures.
  func removeDraft(at place: DraftPlace) {
    drafts.save(ThreadDraft(), at: place)
    try? pictures().files.removeAll(at: place)
  }

  /// The new post that is written stays as a draft of its own, and the next one begins empty.
  func putNewPostAside() async {
    let draft = await drafts.draft(at: .newPost)
    guard let files = try? pictures().files, !draft.isEmpty || !files.pictures(at: .newPost).isEmpty else { return }
    let aside = DraftPlace.another(UUID())
    drafts.save(draft, at: aside)
    // Before it is gone from where it was: when the app ends in between it is there twice, and never nowhere.
    await drafts.written()
    try? files.move(from: .newPost, to: aside)
    drafts.save(ThreadDraft(), at: .newPost)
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
}

/// Whether a post stands alone, answers one or quotes one, which can be found on that relay.
enum PostKind {
  case alone
  case reply(to: Event, seenOn: RelayURL?)
  case quote(of: Event, seenOn: RelayURL?)

  func draft(of post: FinishedPost, by account: PublicKey, createdAt: Int64) throws(ComposeRefusal) -> EventDraft {
    switch self {
    case .alone:
      try .note(post.text, pictures: post.pictures, emoji: post.emoji, warning: post.warning, createdAt: createdAt)
    case .reply(let answered, let relay):
      try .reply(
        post.text, pictures: post.pictures, emoji: post.emoji, warning: post.warning, to: answered, seenOn: relay,
        by: account, createdAt: createdAt)
    case .quote(let quoted, let relay):
      try .quote(
        post.text, pictures: post.pictures, emoji: post.emoji, warning: post.warning, of: quoted, seenOn: relay,
        by: account, createdAt: createdAt)
    }
  }
}
