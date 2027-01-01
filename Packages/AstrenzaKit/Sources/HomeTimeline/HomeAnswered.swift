import NostrKit
import ResolverCore

/// The post a reply answers, as the reply's row says it above the text: whom it answers, and one line of that post. The
/// row keeps the room of both in every state, so nothing that arrives late changes its height.
public struct HomeAnswered: Hashable, Sendable {
  public let id: EventID
  /// The post answered and how far it is known. Once it is stored and drawn, its `post` is cut to one line (`asLine`).
  public var card: HomeCardNote
  /// Who wrote it as the reply's tags say, unchecked; `nil` when they do not.
  let claimed: PublicKey?
  /// The stored profile of the `author`.
  public var profile: HomeProfile?
  /// Who wrote it, stored or claimed, is somebody muted. The post itself is judged only once it is stored.
  var isByMuted = false

  init(id: EventID, hints: NoteHints, claimed: PublicKey?) {
    (self.id, card, self.claimed) = (id, HomeCardNote(id: id, hints: hints), claimed)
  }

  /// `nil` for an event that answers none.
  init?(by event: Event) {
    guard let parent = event.replyReferences?.parent else { return nil }
    let author = parent.author ?? ConversationNotes.onlyPerson(named: event)
    let hints = NoteHints(explicit: parent.relay.map { [$0] } ?? [], author: author, referencing: [event.id])
    self.init(id: parent.id, hints: hints, claimed: author)
  }

  /// Who wrote it: as stored, else as claimed. Nobody while it or they are muted.
  public var author: PublicKey? { card.state == .muted || isByMuted ? nil : writer }

  private var writer: PublicKey? { card.note?.author ?? claimed }

  /// The same with what is known of who wrote it: their profile, unless they are one of the `muted`.
  func known(_ profiles: (PublicKey) -> HomeProfile?, muted: Set<PublicKey>) -> HomeAnswered {
    var answered = self
    answered.isByMuted = writer.map(muted.contains) == true
    answered.profile = answered.author.flatMap(profiles)
    return answered
  }

  /// What opens the post answered: an article by its address once it is stored, as its card does.
  public var opens: PostName { card.post?.name ?? .id(id) }

  /// Their name on one line, once their profile is stored and has one.
  public var name: String? { (profile?.mentionName).flatMap { $0.isEmpty ? nil : $0 } }

  /// The same without the relays the reply names.
  var withoutNamedRelays: HomeAnswered {
    let hints = NoteHints(author: card.hints.author, referencing: card.hints.referencing)
    return HomeAnswered(id: id, hints: hints, claimed: claimed)
  }
}

extension HomeTextRun {
  /// Characters of a text drawn on one line, at most: more than any line has room for.
  static let lineLength = 120

  /// The start of a text on one line: its line breaks and the space at its start are no part of it.
  static func line(_ runs: [HomeTextRun]) -> [HomeTextRun] {
    var line: [HomeTextRun] = []
    var room = lineLength
    for run in runs where room > 0 {
      guard case .text(let text) = run else {
        line.append(run)
        // A name or a link has a length of its own; it is never cut.
        room -= 10
        continue
      }
      var words = ""
      var gap = false
      for character in text {
        guard room > 0 else { break }
        if character.isWhitespace {
          gap = true
          continue
        }
        if gap, !(line.isEmpty && words.isEmpty) { words.append(" ") }
        gap = false
        words.append(character)
        room -= 1
      }
      if gap, !(line.isEmpty && words.isEmpty) { words.append(" ") }
      if !words.isEmpty { line.append(.text(words)) }
    }
    return line
  }

  /// The run as the text of its post has it, as far as its emoji are counted.
  fileprivate var written: String {
    switch self {
    case .text(let text), .hashtag(let text): text
    case .emoji(let shortcode, _): ":\(shortcode):"
    case .link(let label, _): label
    case .mention, .note: ""
    }
  }
}

extension HomePost {
  /// The post as one line of it is drawn: the start of its text with what that names, and what it has instead of one.
  var asLine: HomePost {
    // Of an article its title is the line.
    let runs = HomeTextRun.line((article?.title).map { [.text($0)] } ?? runs)
    var line = HomePost(
      id: id, author: author, createdAt: createdAt, text: runs.map(\.written).joined(), contentWarning: contentWarning,
      body: runs.isEmpty ? body : .text, quote: quote, emoji: emoji, runs: runs)
    line.mentionNames = mentionNames.filter { line.mentions.contains($0.key) }
    line.article = article
    return line
  }

  /// What the reply line needs: the post answered, its author's profile, and what its line draws.
  func answeredJobs(_ wanted: (String, ImageUse) -> ResolveJob?) -> [ResolveJob] {
    guard let answered, answered.card.state != .muted else { return [] }
    let author = answered.profile == nil ? answered.author.map { [ResolveJob.profile($0)] } ?? [] : []
    guard answered.card.note != nil else { return author + [.note(.id(answered.id))] }
    guard let line = answered.card.post, line.contentWarning == nil else { return author }
    return author + line.textJobs(wanted).filter { !author.contains($0) }
  }
}

extension HomeMaterializer {
  /// A new reply's line: the post it answers when it is stored (or of the same ingest), else the last lookup's end,
  /// waiting under `row` as a card does (`withCard`).
  mutating func withAnswered(_ post: HomePost, row: EventID, batch: [EventID: Event]) -> HomePost {
    guard let answered = post.answered else { return post }
    if target(.id(answered.id)) == nil, let note = batch[answered.id] { storeNote(note) }
    if let note = target(.id(answered.id)) { return answering(post, with: note) }
    var post = post
    post.answered?.card.state = cardEnds[.id(answered.id)] ?? .loading
    waitingCards[.id(answered.id), default: []].insert(row)
    return namingWhom(post)
  }

  /// The reply with its line showing the stored `note`, or that it is muted.
  func answering(_ post: HomePost, with note: HomeRepostedNote) -> HomePost {
    guard let id = post.answered?.id else { return post }
    var post = post
    let shown = articles.shown(id)
    let withheld = !note.isDeleted && isMutedNote(shown)
    post.answered?.card.state = withheld ? .muted : .note(note)
    post.answered?.card.post =
      withheld || note.isDeleted ? nil : targetPosts[shown].map { withKnownProfiles($0).asLine }
    return namingWhom(post)
  }

  /// The reply with its line under the verdicts now: its height is the same whatever it says, so it changes at once.
  func withMutedAnswer(_ post: HomePost) -> HomePost {
    guard let answered = post.answered else { return post }
    let isMuted = isMutedNote(articles.shown(answered.id))
    guard let note = target(.id(answered.id)), isMuted != (answered.card.state == .muted) else {
      return namingWhom(post)
    }
    return answering(post, with: note)
  }

  /// The reply with the name its line says, or none.
  private func namingWhom(_ post: HomePost) -> HomePost {
    var post = post
    let muted = post.answered?.id == alwaysShown ? [] : mutedPeople
    post.answered = post.answered?.known({ profiles[$0]?.profile }, muted: muted)
    return post
  }

  /// The muted people from now on. Returns the posts whose reply line changed, in any order.
  public mutating func mute(_ people: Set<PublicKey>) -> [EventID] {
    guard people != mutedPeople else { return [] }
    mutedPeople = people
    var changed: [EventID] = []
    for id in posts.keys where !removed.contains(id) {
      guard var post = posts[id], post.updatingShown({ $0 = withMutedAnswer($0) }) else { continue }
      posts[id] = post
      changed.append(id)
    }
    return rows(of: changed)
  }
}
