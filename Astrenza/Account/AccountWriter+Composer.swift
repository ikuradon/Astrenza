import Compose
import ContentParser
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

  /// `warning`: the post is covered for this reason, which may be empty.
  func post(_ text: String, pictures: [UploadedPicture] = [], warning: String? = nil) async throws(WriteProblem) {
    try await taps.carryOut { () async throws(WriteProblem) in
      try await publish { createdAt throws(ComposeRefusal) in
        try .note(text, pictures: pictures, warning: warning, createdAt: createdAt)
      }
    }
  }

  func reply(
    _ text: String, pictures: [UploadedPicture] = [], warning: String? = nil, to post: EventID
  ) async throws(WriteProblem) {
    try await taps.carryOut { () async throws(WriteProblem) in
      let parent = try await stored(post)
      let hint = await relayHint(for: parent.pubkey)
      try await publish { [account] createdAt throws(ComposeRefusal) in
        try .reply(
          text, pictures: pictures, warning: warning, to: parent, seenOn: hint, by: account, createdAt: createdAt)
      }
    }
  }

  func quote(
    _ text: String, pictures: [UploadedPicture] = [], warning: String? = nil, of post: EventID
  ) async throws(WriteProblem) {
    try await taps.carryOut { () async throws(WriteProblem) in
      let quoted = try await stored(post)
      let hint = await relayHint(for: quoted.pubkey)
      try await publish { [account] createdAt throws(ComposeRefusal) in
        try .quote(
          text, pictures: pictures, warning: warning, of: quoted, seenOn: hint, by: account, createdAt: createdAt)
      }
    }
  }

  /// The draft's text as it is posted, each person in it with a relay their posts are found on.
  func written(_ draft: PostDraft) async -> String {
    var relays: [PublicKey: RelayURL] = [:]
    for person in draft.mentioned { relays[person] = await relayHint(for: person) }
    return draft.written(seenOn: relays)
  }

  func draft(at place: DraftPlace) -> PostDraft {
    (try? backend.drafts(for: account).draft(at: place, account: account)) ?? PostDraft()
  }

  /// An empty one removes the draft. Private keys are left out of it: they never go into the store.
  func saveDraft(_ draft: PostDraft, at place: DraftPlace) {
    var draft = draft
    draft.text = DraftTags.withoutPrivateKeys(draft.text)
    draft.contentWarning = draft.contentWarning.map(DraftTags.withoutPrivateKeys)
    try? backend.drafts(for: account).saveDraft(draft, at: place, account: account)
  }
}
