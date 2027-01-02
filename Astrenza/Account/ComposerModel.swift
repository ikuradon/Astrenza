import Compose
import HomeTimeline
import NostrKit
import Observation
import Store
import StoreCore
import SwiftUI
import TimelineSources

/// What the composer holds (docs/spec.md, W1, W2, W7 and W8): the post, or the posts of a thread, and their pictures,
/// kept as the draft of their place until they are out, and what is shown beside them.
@MainActor @Observable
final class ComposerModel {
  /// The post a reply answers or a quote shows, as far as the device has it.
  enum Subject: Equatable {
    case loading
    case post(HomePost)
    case missing
  }

  /// Which of the posts is being signed and handed over, counted from one.
  struct Sending: Equatable {
    let number: Int
    let count: Int
  }

  let place: DraftPlace
  /// What is written, whom its names stand for, and the content warnings.
  private(set) var thread = ThreadDraft() {
    didSet { if thread != oldValue { problem = nil } }
  }
  /// The post of the thread that is being written.
  private(set) var index = 0
  /// Where the text goes on, as the editor says; nil: at its end. The app never sets it otherwise (decision 0013).
  var selection: TextSelection?
  /// The draft of the place was read. Nothing is written before that, or it would take the draft's place unseen.
  private(set) var isOpen = false
  private(set) var isPosting = false
  private(set) var sending: Sending?
  /// Everything was posted: the composer closes, and nothing of it is posted or kept again.
  private(set) var isPosted = false
  /// Why the last try did not post the text.
  private(set) var problem: WriteProblem?
  private(set) var subject = Subject.loading
  let author: ComposerAuthor
  let pictures: ComposerPictures
  let people = ComposerPeople()
  /// The draft as it is stored; nil: the store did not take it, and it is saved again at the next chance.
  @ObservationIgnored private var kept: ThreadDraft? = ThreadDraft()
  /// The composer is gone from the screen.
  @ObservationIgnored private var isClosed = false
  /// Whom the composer was opened for.
  @ObservationIgnored private let person: ComposedPerson?
  /// A new quote tells whose post it is, as it was set when the composer opened.
  @ObservationIgnored var tellsQuoted = AppPreferences.shared.tellsQuoted
  /// The reasons of warnings that were taken away, should they come back, by post.
  @ObservationIgnored private var reasons: [String: String] = [:]

  init(writer: AccountWriter, place: DraftPlace, mentioning person: ComposedPerson? = nil) {
    author = ComposerAuthor(writer)
    self.place = place
    self.person = person
    pictures = ComposerPictures(author: author, place: place)
  }

  /// Whose draft it is, and who posts it (`ComposerAuthor`).
  var home: AccountWriter { author.home }
  var writer: AccountWriter { author.writer }

  /// The post that is being written.
  var draft: PostDraft {
    get { thread[index] }
    set { thread[index] = newValue }
  }

  var text: String {
    get { draft.text }
    set { draft.text = newValue }
  }

  /// A picture alone is a post too; a post with nothing in it is left out of its thread.
  var canPost: Bool {
    isOpen && !isPosting && !isPosted && !author.isChanging && pictures.adding == 0
      && thread.posts.contains(where: hasContent)
  }

  // MARK: - The draft

  /// Brings back the draft of the place.
  func open() async {
    guard !isOpen else { return }
    var thread = await home.draft(at: place)
    let untold = await leftOut(of: thread)
    // Before anything else: only the store of who posts it knows what of the thread is out.
    let isLeft = await !takeAuthor(of: &thread)
    let (first, signed) = (thread.posts[0].id, thread.signed)
    // The app ended while the first post was handed over. When the store has it, it goes out from there.
    let isOut = if let signed { await writer.read { try $0.event(id: signed) } != nil } else { false }
    let last = isOut ? signed : thread.after
    let isGone = if let last { await writer.isGone(last) } else { false }
    guard !isOpen, !isClosed else { return }
    pictures.open(posts: thread.posts.map(\.id))
    // Pictures alone are a draft too, which keeps its ticks.
    if let untold, pictures.items.isEmpty { thread[0].notTold = [untold] }
    // What another account uploaded is no use to this one.
    if isLeft { pictures.authorChanged() }
    thread.signed = nil
    if let signed, isOut {
      thread.firstIsOut(as: signed)
      await pictures.posted(first)
    }
    if isGone { thread.lastIsGone() }
    self.thread = thread
    // Where it was left; a rest that could not be posted, where it goes on.
    index = last == nil ? thread.posts.count - 1 : 0
    begin(with: person)
    // The person alone is nothing written: it is kept once there is more.
    kept = home.drafts.isRefused(at: place) ? nil : toKeep
    // One that waits for its account stays as it is until something is written.
    if signed != nil, !isLeft { keep(toKeep) }
    isOpen = true
    if isLeft { await sayWhoPosts() }
  }

  /// From here on `author` says who posts it. False: that account cannot.
  private func takeAuthor(of thread: inout ThreadDraft) async -> Bool {
    guard let account = thread.account else { return true }
    thread.account = nil
    let canPost = await author.change(to: account, for: place)
    await author.readProfile()
    return canPost
  }

  private func begin(with person: ComposedPerson?) {
    guard let person, !draft.mentioned.contains(person.key) else { return }
    let sign = text.last?.isWhitespace == false ? " @" : "@"
    text += sign + draft.mention(person, shortKey: HomeKeyLabel.short(person.key)) + " "
  }

  /// Pictures are kept with the draft at once.
  func addPictures(_ picks: [ComposerPictures.Pick]) async {
    problem = nil
    let isTooMany = picks.count > pictures.room(in: draft.id)
    let refused = await pictures.add(picks, to: draft.id)
    // They name the post they are of: it must be in the draft that is kept.
    keepDraft()
    if let refused { problem = refused } else if isTooMany { problem = .tooManyPictures }
  }

  /// Something the composer was asked for cannot be done.
  func refuse(_ new: WriteProblem) { problem = new }

  /// What stays when the composer closes. Blank space alone is nothing, and a warning is something as long as it says
  /// why or covers a picture: that one must not be posted without it later.
  var toKeep: ThreadDraft {
    var kept = thread.compactMap { post in
      guard post.isBlank else { return post }
      guard pictures.has(post.id) || post.contentWarning?.isEmpty == false else { return nil }
      var post = post
      post.text = ""
      return post
    }
    if writer !== home, !kept.isEmpty || !pictures.items.isEmpty { kept.account = writer.account }
    return kept
  }

  func keepDraft() {
    let draft = toKeep
    guard isOpen, !isPosted, kept != draft else { return }
    keep(draft)
  }

  private func keep(_ draft: ThreadDraft) {
    home.saveDraft(draft, at: place)
    kept = draft
    guard !draft.isEmpty else { return }
    Task {
      guard await !home.drafts.isWritten(at: place) else { return }
      if kept == draft { kept = nil }
      if isClosed {
        home.tell(.draftNotKept)
      } else if !isPosting, problem == nil {
        problem = .draftNotKept
      }
    }
  }

  /// The writing goes on with another draft, `puttingAside`: with a new post, for which the one there is makes room. False:
  /// what is written could not be kept, so the composer stays with it and says why.
  func leave(puttingAside: Bool = false) async -> Bool {
    guard isOpen else { return false }
    keepDraft()
    // Nothing more is written or kept from here on.
    isOpen = false
    var refused: WriteProblem?
    if await !home.drafts.isWritten(at: place) {
      (kept, refused) = (nil, .draftNotKept)
    } else if puttingAside, await !home.putNewPostAside() {
      refused = .noRoomForDraft
    }
    if let refused {
      (isOpen, problem) = (true, refused)
      return false
    }
    pictures.close()
    return true
  }

  func deleteDraft() {
    pictures.close()
    isOpen = false
    home.removeDraft(at: place)
  }

  func close() {
    isClosed = true
    keepDraft()
    pictures.close()
    if !isPosting { author.close() }
  }

  // MARK: - The content warning

  /// The post is covered until its reader wants to see it.
  var isCovered: Bool {
    get { draft.contentWarning != nil }
    set {
      if let reason = draft.contentWarning { reasons[draft.id] = reason }
      draft.contentWarning = newValue ? reasons[draft.id] ?? "" : nil
    }
  }

  /// Why; it may be left empty.
  var warning: String {
    get { draft.contentWarning ?? "" }
    set { if isCovered { draft.contentWarning = newValue } }
  }
}

/// Who posts it (docs/spec.md, "The composer").
extension ComposerModel {
  /// Once a post of the thread is out, the rest is its account's too.
  var canChangeAccount: Bool { isOpen && !isPosting && !isPosted && !author.isChanging && thread.after == nil }

  /// Another account of this device posts it from now on. Nothing of what is written changes.
  func write(as account: PublicKey) async {
    guard canChangeAccount, account != writer.account else { return }
    problem = nil
    guard await author.change(to: account, for: place) else { return await sayWhoPosts() }
    pictures.authorChanged()
    keepDraft()
    await author.readProfile()
  }

  private func sayWhoPosts() async {
    await author.readProfile()
    if !isClosed { problem = .accountNotReady(instead: author.name) }
  }
}

/// A thread (docs/spec.md, "Threads"): one post is written at a time.
extension ComposerModel {
  func canShow(_ number: Int) -> Bool { !isPosting && thread.posts.indices.contains(number) }

  func show(_ number: Int) {
    guard canShow(number), number != index else { return }
    ComposerTextEdit.endConversion()
    index = number
    selection = nil
  }

  var canAddPost: Bool {
    isOpen && !isPosting && !isPosted && pictures.adding == 0 && thread.posts.count < ThreadDraft.limit
      && hasContent(draft)
  }

  /// Another one after the one being written.
  func addPost() {
    guard canAddPost else { return }
    ComposerTextEdit.endConversion()
    thread.add(after: index)
    index += 1
    selection = nil
  }

  var canRemovePost: Bool { !isPosting && pictures.adding == 0 && thread.posts.count > 1 }

  /// Takes the post being written out of the thread, with its pictures.
  func removePost() {
    guard canRemovePost else { return }
    ComposerTextEdit.endConversion()
    let (post, removed) = (draft.id, index)
    index = max(0, removed - 1)
    thread.remove(at: removed)
    selection = nil
    keepDraft()
    pictures.removeAll(of: post)
  }
}

/// Posting (docs/spec.md, "Posting" and "Threads").
extension ComposerModel {
  /// Posts one after the other, each as an answer to the one before. Nothing is out before all of it was checked and every
  /// picture is on the server; when one fails after that, it and those after it stay as the draft.
  func post() async {
    guard canPost else { return }
    isPosting = true
    defer {
      (isPosting, sending) = (false, nil)
      if isClosed { author.close() }
    }
    problem = nil
    leaveOutEmptyPosts()
    // The app may end before the first one is stored.
    keepDraft()
    var sent = 0
    do throws(WriteProblem) {
      if let after = thread.after, await writer.isGone(after) { thread.lastIsGone() }
      let first = try await writer.kind(at: place, after: thread.after)
      let posts = try await checked(as: first)
      guard let uploaded = try await pictures.upload() else { return }
      var (kind, count) = (first, posts.count)
      index = 0
      for (id, post) in posts {
        if count > 1 { sending = Sending(number: sent + 1, count: count) }
        var post = post
        post.pictures = uploaded[id] ?? []
        let event = try await writer.send(post, as: kind) { [self] id throws(WriteProblem) in
          try await isSigned(as: id)
        }
        sent += 1
        guard sent < count else { break }
        thread.firstIsOut(as: event.id)
        keep(toKeep)
        await pictures.posted(id)
        kind = await writer.kind(after: event)
      }
    } catch {
      // It was not handed over.
      thread.signed = nil
      keepDraft()
      problem = sent == 0 ? error : .threadStopped(sent: sent, error)
      return
    }
    isPosted = true
    ActionSound.sent.play()
    keep(ThreadDraft())
    await pictures.posted(draft.id, isLast: true)
  }

  /// Written down before anything has the post: when the app ends right after, nothing goes out twice. One that cannot be
  /// written down does not go out.
  private func isSigned(as id: EventID) async throws(WriteProblem) {
    thread.signed = id
    keep(toKeep)
    guard await home.drafts.isWritten(at: place) else { throw .notStored }
  }

  private func leaveOutEmptyPosts() {
    let shown = draft.id
    let left = thread.compactMap { hasContent($0) ? $0 : nil }
    guard left.posts.count < thread.posts.count else { return }
    // Before the thread is shorter.
    index = 0
    thread = left
    index = left.posts.firstIndex { $0.id == shown } ?? left.posts.count - 1
  }

  /// The posts as they go out, but for the addresses of their pictures. One that would be refused is shown.
  private func checked(as first: PostKind) async throws(WriteProblem) -> [(id: String, post: FinishedPost)] {
    var posts: [(id: String, post: FinishedPost)] = []
    for (number, draft) in thread.posts.enumerated() {
      var post = await writer.finished(draft)
      posts.append((draft.id, post))
      post.pictures = pictures.expected(of: draft.id)
      do throws(WriteProblem) {
        try await writer.check(post, as: number == 0 ? first : .alone)
      } catch {
        index = number
        throw error
      }
    }
    return posts
  }
}

/// What is shown beside the text.
extension ComposerModel {
  /// Reads the account's profile and the answered or quoted post from the store.
  func readSurroundings() async {
    await author.readProfile()
    guard let id = subjectID else { return }
    // A post of the thread is in the store of who posted it.
    let reader = thread.after == nil ? home : writer
    let petnames = home.petnames.names
    let post = await reader.read { try Self.post(id, in: $0, petnames: petnames) } ?? reader.lent[id]?.post
    guard !Task.isCancelled else { return }
    subject = post.map(Subject.post) ?? .missing
  }
}
