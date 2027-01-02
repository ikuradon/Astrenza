import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import TimelineSources
import ZapCore

/// What people did with the post (docs/spec.md, "Post detail"): who reacted, with what, and who reposted it. What relays
/// have comes into the store, and the row under the post shows what that holds.
extension PostDetailModel {
  static func reactionsSpec(of post: EventID, author: PublicKey, since: Int64 = 0, isMobileData: Bool) -> QuerySpec {
    // No coverage, as for the replies.
    var spec = QuerySpec(
      authors: [], kinds: PostReactions.kinds, tags: ["e": [post.hex]], since: since, pages: isMobileData ? 2 : 10,
      recordsCoverage: false)
    spec.recipients = [author]
    return spec
  }

  /// `since`: only what is new; else everything.
  func askForReactions(on sync: any AccountSync, since: Int64 = 0) async {
    guard let author = source.openedAuthor, let post = source.thread?.opened.id else { return }
    var spec = Self.reactionsSpec(of: post, author: author, since: since, isMobileData: isMobileData)
    spec.hints = await places(of: [post])
    let asked = Int64(Date.now.timeIntervalSince1970)
    guard let end = await ended(spec, on: sync), isCurrent(sync) else { return }
    reactionsKnownUntil = max(reactionsKnownUntil, asked)
    let more = Self.cutRelays(end)
    if !more.isEmpty || since == 0 {
      source.reactions.asked(isCut: !more.isEmpty, isUnanswered: Self.isUnanswered(end))
      start { await self.countReactions(of: post, on: more, sync) }
    }
    await readReactions()
    if since == 0 { deletionsAsked = [] }
    await askForDeletions(like: spec, on: sync)
  }

  /// For the number of its quotes. The conversation asks for those with an `e` tag, with the answers.
  func askForQuotes(on sync: any AccountSync) async {
    guard let author = source.openedAuthor, let post = source.thread?.opened.id else { return }
    let spec = PostQuotesFeed.spec(
      of: post, by: .quote, author: author, hints: await places(of: [post]), isMobileData: isMobileData)
    guard await ended(spec, on: sync) != nil, isCurrent(sync) else { return }
    await readReactions()
  }

  /// Whether somebody took a reaction back: some relays send both, and none says so with the reaction.
  private func askForDeletions(like reactions: QuerySpec, on sync: any AccountSync) async {
    guard !isMobileData, isCurrent(sync) else { return }
    let new = source.reactions.events.subtracting(deletionsAsked).sorted().prefix(500)
    deletionsAsked.formUnion(new)
    for start in stride(from: new.startIndex, to: new.endIndex, by: 100) {
      var spec = reactions
      (spec.kinds, spec.since, spec.pages) = ([5], 0, 2)
      spec.tags = ["e": new[start..<min(start + 100, new.endIndex)].map(\.hex)]
      _ = await ended(spec, on: sync)
    }
    if !new.isEmpty, isCurrent(sync) { await readReactions() }
  }

  /// Reads them from the store again.
  func readReactions() async {
    guard let read = try? await feed?.readReactions(to: named, mutes: source.mutes) else { return }
    source.take(read)
    showZaps()
  }

  /// Opens the list of who did something with the post, at one part of it, or without one the emoji to react with.
  func openReactions(at part: PostReactionsPart?) {
    if let part { return openPeople(from: .at(part)) }
    // Of an article the version shown: the store has no other.
    if let post = (source.thread?.opened.id).flatMap(source.post) { session.writer.chooseEmoji(for: post.id) }
  }

  func openPeople(from first: PostPeopleStart) {
    guard let post = source.thread?.opened.id else { return }
    session.writer.reacting = ReactionSheet(source: source, post: post, start: first)
    let people = source.reactions.parts(on: post).flatMap { source.reactions.people(of: $0, on: post) }
    start { await self.readProfiles(of: Array(Set(people).prefix(Self.peopleRead))) }
  }

  /// People of the list whose stored profiles are read when it opens; the others' are looked up as they show.
  private static let peopleRead = 1_000

  private func readProfiles(of people: [PublicKey]) async {
    guard let stored = try? await feed?.profiles(of: people) else { return }
    source.take(profiles: stored)
  }
}

/// The post's zaps (docs/spec.md, "Zaps"): the receipts the store and the relays have, of which only those count that
/// the server of the author's address signed.
extension PostDetailModel {
  static func zapsSpec(of post: EventID, author: PublicKey) -> QuerySpec {
    // No coverage, as for the replies.
    var spec = QuerySpec(
      authors: [], kinds: [ZapReceipt.kind], tags: ["e": [post.hex]], pages: 10, recordsCoverage: false)
    spec.recipients = [author]
    return spec
  }

  func askForZaps(_ sync: any AccountSync) async {
    guard ZapFeature.isOn, let author = source.openedAuthor, let post = source.thread?.opened.id else { return }
    await countZaps()
    let end = await ended(Self.zapsSpec(of: post, author: author), on: sync)
    guard end != nil, isCurrent(sync) else { return }
    await countZaps()
    source.reactions.askedForZaps(isUnanswered: Self.isUnanswered(end))
  }

  /// Whether a batch the store took has a receipt for the post: others ask for them too, as Mentions does.
  func hasReceipt(_ batch: [Event]) -> Bool {
    guard ZapFeature.isOn, let post = source.thread?.opened.id.hex else { return false }
    return batch.contains { $0.kind == ZapReceipt.kind && $0.tags(named: "e").first?.value == post }
  }

  /// One count at a time, and one for all who ask meanwhile: a count that waits for a slow server would put what it read
  /// before over a later sum.
  func countZaps() async {
    zapsAreDue = true
    while let counting { await counting.value }
    guard zapsAreDue, let author = source.openedAuthor, let post = source.thread?.opened.id else { return }
    zapsAreDue = false
    let count = Task {
      await countZaps(of: post, by: author)
      counting = nil
    }
    counting = count
    await count.value
  }

  /// The sum counts whoever sent it; the list of them leaves out whom the account mutes.
  private func showZaps() {
    guard let zaps else { return }
    let muted = source.mutes.people
    source.reactions.take(zaps: zaps.senders.filter { !muted.contains($0.key) }, satoshis: zaps.satoshis)
  }

  /// The author's server is asked for its key only when there is a receipt to check.
  private func countZaps(of post: EventID, by author: PublicKey) async {
    let filter = Filter(kinds: [ZapReceipt.kind], tagValues: ["e": [post.hex]])
    let receipts = await session.writer.read {
      try $0.events(matching: filter).compactMap(ZapReceipt.init).filter { $0.post == post && $0.recipient == author }
    }
    guard let receipts, !receipts.isEmpty, let receiver = await session.zapReceiver(of: author) else { return }
    let total = await Task.detached { ZapTotal(receipts.filter { $0.counts(for: receiver) }) }.value
    guard total.amount > 0, total != zaps else { return }
    zaps = total
    showZaps()
    await readProfiles(of: source.reactions.zaps.prefix(PostReactions.namedOfEach).map(\.person))
  }
}
