import Compose
import HomeTimeline
import NostrKit
import Store
import StoreCore
import TimelineSources

/// The post a composer is about: the one it answers or quotes, or the last one of its thread that is out.
extension ComposerModel {
  /// The post above the first one: the one it answers, or the last one of its thread that is out.
  var above: EventID? {
    if let after = thread.after { return after }
    return if case .reply(let post) = place { post } else { nil }
  }

  var showsAnswered: Bool { index == 0 && above != nil }

  /// A quote is the first post of its thread.
  var showsQuoted: Bool {
    guard case .quote = place else { return false }
    return index == 0 && thread.after == nil
  }

  /// Whom a new quote does not tell, by the setting: whose post it is. Nil for a draft, which keeps its ticks.
  func leftOut(of thread: ThreadDraft) async -> PublicKey? {
    guard !tellsQuoted, thread.isEmpty, case .quote = place else { return nil }
    await readSubject()
    return people.subject?.pubkey
  }

  func hasContent(_ post: PostDraft) -> Bool { !post.isBlank || pictures.has(post.id) }

  var length: PostDraft.Length {
    draft.length(withAddresses: pictures.items(of: draft.id).count + (showsQuoted ? 1 : 0))
  }

  /// The post `subject` is about.
  var subjectID: EventID? {
    guard above == nil, case .quote(let post) = place else { return above }
    return post
  }

  nonisolated static func post(
    _ id: EventID, in store: any EventStore, petnames: Petnames = .none
  ) throws -> HomePost? {
    guard var post = try store.event(id: id).flatMap(HomePost.init(event:)) else { return nil }
    post.profile = petnames.profile(try profile(of: post.author, in: store), of: post.author)
    for person in post.mentions {
      post.mentionNames[person] = petnames.profile(try profile(of: person, in: store), of: person)?.name
    }
    return post
  }

  nonisolated static func profile(of author: PublicKey, in store: any EventStore) throws -> HomeProfile? {
    guard let event = try store.events(matching: Filter(authors: [author], kinds: [0], limit: 1)).first,
      let metadata = ProfileMetadata(event: event)
    else { return nil }
    return HomeProfile(metadata, emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
  }
}

extension PostDraft {
  mutating func mention(_ person: ComposedPerson, shortKey: String) -> String {
    mention(person.key, named: person.name, shortKey: shortKey)
  }
}
