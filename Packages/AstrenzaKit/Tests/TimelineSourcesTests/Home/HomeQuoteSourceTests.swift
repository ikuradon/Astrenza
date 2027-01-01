import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Quote cards": a quote card sizes to its note. The note arriving, going, changing its layout or being
/// revealed is a declared height change of the quoting row (or of the repost that draws the quoting note), held during
/// a momentum like every growth.
@MainActor @Suite(.hangCap)
struct HomeQuoteSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  let carol = Fix.key(3)
  let dave = Fix.key(4)

  private func makeSource(_ page: [Event], context: [Event] = [], mutant: HomeTimelineMutant? = nil) -> (
    HomeTimelineSource, SourceBatchRecorder
  ) {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, context: context, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func quote(of quoted: Event, at second: Int64 = 100, by author: PublicKey? = nil) -> Event {
    Fix.event(author ?? alice, second, tags: [["q", quoted.id.hex]], content: "quoting")
  }

  private func covered(_ second: Int64 = 50) -> Event {
    Fix.event(carol, second, tags: [["content-warning", "spoiler"]], content: "covered")
  }

  /// The layout of the quote card a row draws: its own, else its repost's target's.
  private func quoteLayout(_ source: HomeTimelineSource, _ event: Event) -> HomeQuoteLayout? {
    guard case .post(let post)? = source.row(HomeTimelineSource.rowID(event.id))?.content else { return nil }
    let layout = HomeTimelineSource.layout(of: post)
    if case .post(let target) = layout.repost { return target.quote }
    return layout.quote
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  /// The batches after `count`, in order.
  private func since(_ count: Int, _ recorder: SourceBatchRecorder) -> ArraySlice<TimelineApplyBatch> {
    recorder.batches.dropFirst(count)
  }

  /// A note stored after its quote showed replaces the small card: the quoting row declares its height change in the
  /// batch that applies it. The `quoteGrowthUndeclared` mutant leaves it undeclared.
  @Test(arguments: [nil, HomeTimelineMutant.quoteGrowthUndeclared])
  func aNoteStoredLaterDeclaresItsQuotesHeightChange(mutant: HomeTimelineMutant?) {
    let quoted = Fix.event(carol, 50, content: "the quoted note")
    let quoting = quote(of: quoted)
    let (source, recorder) = makeSource([quoting, Fix.event(bob, 90)], mutant: mutant)
    #expect(quoteLayout(source, quoting) == .small)
    let before = recorder.batches.count
    source.receive([quoted])
    recorder.tick(source)
    let batch = since(before, recorder).first
    #expect(batch?.updatedIDs.contains(ids([quoting])[0]) == true)
    #expect(quoteLayout(source, quoting) == .note(media: nil))
    if mutant == nil {
      #expect(batch?.heightChanges.keys.sorted() == ids([quoting]))
      #expect(batch?.heightChanges[ids([quoting])[0]] == .some(nil))
    } else {
      #expect(batch?.heightChanges.isEmpty == true)
    }
  }

  /// A newer version of the article a card shows has other words: the row declares that like the card's arrival, and it
  /// waits while the list moves under a finger's momentum.
  @Test func anArticleThatChangesDeclaresItsQuotesHeightChange() {
    func article(_ second: Int64, _ title: String) -> Event {
      Fix.event(carol, second, kind: PostKinds.article, tags: [["d", "a"], ["title", title]], content: "text")
    }
    let address = EventCoordinate(kind: PostKinds.article, pubkey: carol, identifier: "a").description
    let quoting = Fix.event(alice, 100, tags: [["q", address]], content: "quoting")
    let (source, recorder) = makeSource([quoting, Fix.event(bob, 90)])
    for version in [article(50, "One line"), article(200, "A title that goes on for more than one line of the card")] {
      let hold = FakeHold()
      (hold.decelerating, hold.band) = (true, Set(ids([quoting])))
      source.growthHold = hold
      recorder.tick(source)
      let before = recorder.batches.count
      source.receive([version])
      recorder.tick(source)
      #expect(since(before, recorder).allSatisfy { $0.heightChanges.isEmpty })
      hold.decelerating = false
      recorder.tick(source)
      #expect(since(before, recorder).flatMap(\.heightChanges.keys) == ids([quoting]))
    }
  }

  /// A reply says nothing of the muted person it answers: not while their post is looked for, nor when it is not found.
  /// Their name comes and goes with the mute.
  @Test func aReplyToAMutedPersonDoesNotNameThem() {
    func rules(_ people: [PublicKey], _ version: Int) -> MuteRules {
      MuteRules(people.map { MuteItem(kind: .person, value: $0.hex) }, account: nil, at: 0, version: version)
    }
    let parent = Fix.event(carol, 50, content: "the post answered")
    let reply = Fix.event(alice, 100, tags: [["e", parent.id.hex, "", "reply"], ["p", carol.hex]], content: "yes")
    let profile = Fix.event(carol, 10, kind: 0, content: #"{"name":"Carol"}"#)
    let source = HomeTimelineSource(authors: [alice, bob], mutes: rules([carol], 1), host: .manual())
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    var answered: HomeAnswered? {
      guard case .post(let post)? = source.row(HomeTimelineSource.rowID(reply.id))?.content else { return nil }
      return post.answered
    }
    source.start([reply], context: [profile], cut: false)
    recorder.tick(source)
    #expect(answered?.card.state == .loading && answered?.author == nil && answered?.name == nil)
    source.receive(resolved: [.notes(notFound: [parent.postName], failed: [])])
    recorder.tick(source)
    #expect(answered?.card.state == .notFound && answered?.name == nil)
    source.setMutes(rules([], 2))
    recorder.tick(source)
    #expect(answered?.name == "Carol")
    source.setMutes(rules([carol], 3))
    recorder.tick(source)
    #expect(answered?.author == nil && answered?.name == nil)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
  }

  /// What a reply answers has two lines of its own from the start: they fill without a change of the row's height.
  @Test func thePostAReplyAnswersArrivesWithoutAHeightChange() {
    let parent = Fix.event(carol, 50, content: "the post answered")
    let reply = Fix.event(alice, 100, tags: [["e", parent.id.hex, "", "reply"]], content: "yes")
    let (source, recorder) = makeSource([reply, Fix.event(bob, 90)])
    let before = recorder.batches.count
    source.receive([parent])
    recorder.tick(source)
    let batch = since(before, recorder).first
    #expect(batch?.updatedIDs == Set(ids([reply])) && batch?.heightChanges.isEmpty == true)
    #expect(source.materializer.post(reply.id)?.answered?.card.post?.text == "the post answered")
  }

  /// A lookup that ends without the note ("not found", then "failed" for another) keeps the small card: its line
  /// changes, its height does not.
  @Test func aNoteNotFoundOrFailedDeclaresNothing() {
    let missing = Fix.event(carol, 50)
    let failing = Fix.event(dave, 40)
    let first = quote(of: missing)
    let second = quote(of: failing, at: 95)
    let (source, recorder) = makeSource([first, second])
    let before = recorder.batches.count
    source.receive(resolved: [.notes(notFound: [missing.postName], failed: [failing.postName])])
    recorder.tick(source)
    let after = since(before, recorder)
    #expect(after.contains { $0.updatedIDs.contains(ids([first])[0]) })
    #expect(after.allSatisfy { $0.heightChanges.isEmpty })
    #expect(quoteLayout(source, first) == .small && quoteLayout(source, second) == .small)
  }

  /// The quoted note's single picture without `dim` learns its size: the quoting row's layout changes, declared; a
  /// picture becoming ready, or the quoted author's profile, changes what it draws only.
  @Test func theQuotedPicturesSizeDeclaresAndItsAuthorDoesNot() throws {
    let photo = "https://media.example.com/q.jpg"
    let quoted = Fix.event(carol, 50, content: "look \(photo)")
    let quoting = quote(of: quoted)
    let (source, recorder) = makeSource([quoting], context: [quoted])
    #expect(quoteLayout(source, quoting) == .note(media: .single(aspect: HomeMediaLayout.capAspect)))
    var before = recorder.batches.count
    source.receive([Fix.profile(carol, 10, name: "Carol")])
    source.receive(resolved: [.image(photo, .media)])
    recorder.tick(source)
    #expect(since(before, recorder).contains { $0.updatedIDs.contains(ids([quoting])[0]) })
    #expect(since(before, recorder).allSatisfy { $0.heightChanges.isEmpty })
    before = recorder.batches.count
    source.receive(resolved: [.pictureSize(photo, try #require(PictureSize(width: 1600, height: 900)))])
    recorder.tick(source)
    #expect(since(before, recorder).first?.heightChanges.keys.sorted() == ids([quoting]))
    #expect(quoteLayout(source, quoting) == .note(media: .single(aspect: 178)))
  }

  /// The note's author deletes it after it showed: the quoting row goes back to the small card, a declared shrink.
  @Test func aNoteDeletedAfterItShowedDeclaresTheShrink() {
    let quoted = Fix.event(carol, 50)
    let quoting = quote(of: quoted)
    let (source, recorder) = makeSource([quoting], context: [quoted])
    #expect(quoteLayout(source, quoting) == .note(media: nil))
    let before = recorder.batches.count
    source.receive([Fix.deletion(carol, 300, of: [quoted.id])])
    recorder.tick(source)
    #expect(since(before, recorder).first?.heightChanges.keys.sorted() == ids([quoting]))
    #expect(quoteLayout(source, quoting) == .small)
  }

  /// A note that arrives during a momentum waits, with everything the row gets meanwhile, and applies, declared, in the
  /// batch that ends the momentum, with the held top insert. The `quoteGrowthIgnoresHold` mutant applies it at once,
  /// while the list decelerates.
  @Test(arguments: [nil, HomeTimelineMutant.quoteGrowthIgnoresHold])
  func aNoteWaitsForTheMomentumsEndAndAppliesInTheReleaseBatch(mutant: HomeTimelineMutant?) {
    let quoted = Fix.event(carol, 50)
    let quoting = quote(of: quoted)
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([quoting, other], mutant: mutant)
    let hold = FakeHold()
    hold.band = Set(ids([quoting, other]))
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let before = recorder.batches.count
    source.receive([quoted])
    recorder.tick(source)
    source.receive([Fix.profile(alice, 50, name: "Alice")])
    recorder.tick(source)
    source.receive([Fix.event(bob, 300)])
    recorder.tick(source)
    let moving = since(before, recorder)
    if mutant != nil {
      #expect(moving.contains { $0.heightChanges.keys.contains(ids([quoting])[0]) })
      return
    }
    #expect(moving.allSatisfy { $0.heightChanges.isEmpty && $0.insertedIDs.isEmpty })
    #expect(source.changes.heldCount == 2)
    #expect(quoteLayout(source, quoting) == .small)
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.count == released + 1)
    let batch = recorder.batches.last
    #expect(batch?.insertedIDs.count == 1)
    #expect(batch?.heightChanges.keys.sorted() == ids([quoting]))
    #expect(source.changes.heldCount == 0)
    #expect(quoteLayout(source, quoting) == .note(media: nil))
    guard case .post(let post)? = source.row(ids([quoting])[0])?.content else {
      Issue.record("not a post row")
      return
    }
    #expect(post.profile?.name == "Alice")
  }

  /// During a drag (a finger on the list, no momentum) a note applies at once, declared.
  @Test func aNoteDuringADragAppliesAtOnce() {
    let quoted = Fix.event(carol, 50, content: String(repeating: "a long quoted note ", count: 60))
    let quoting = quote(of: quoted)
    let (source, recorder) = makeSource([quoting])
    let hold = FakeHold()
    hold.band = Set(ids([quoting]))
    source.growthHold = hold
    hold.tracking = true
    recorder.tick(source)
    source.receive([quoted])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == ids([quoting]))
    #expect(source.changes.heldCount == 0)
  }
}

// MARK: The reveal, reposts, removal and restore
extension HomeQuoteSourceTests {
  /// The reveal of a covered note is a declared change of its row in the next batch, for that row only. The
  /// `quoteRevealUndeclared` mutant leaves it undeclared.
  @Test(arguments: [nil, HomeTimelineMutant.quoteRevealUndeclared])
  func aRevealDeclaresItsRowsHeightChange(mutant: HomeTimelineMutant?) {
    let note = covered()
    let first = quote(of: note)
    let second = quote(of: note, at: 95, by: bob)
    let (source, recorder) = makeSource([first, second], context: [note], mutant: mutant)
    #expect(quoteLayout(source, first) == .covered && quoteLayout(source, second) == .covered)
    let before = recorder.batches.count
    source.perform(.revealQuote(first.id))
    recorder.tick(source)
    let batch = since(before, recorder).first
    #expect(batch?.updatedIDs == [ids([first])[0]])
    #expect(quoteLayout(source, first) == .note(media: nil) && quoteLayout(source, second) == .covered)
    if mutant == nil {
      #expect(batch?.heightChanges.keys.sorted() == ids([first]))
    } else {
      #expect(batch?.heightChanges.isEmpty == true)
    }
    // A second tap, and a tap on a row without a covered note, change nothing.
    let revealed = recorder.batches.count
    source.perform(.revealQuote(first.id))
    source.perform(.revealQuote(Fix.event(bob, 1).id))
    recorder.tick(source)
    #expect(since(revealed, recorder).isEmpty)
  }

  /// A reveal whose tick finds the list decelerating (a momentum began after the tap) waits like every growth and
  /// applies, declared, when the momentum ends.
  @Test func aRevealWaitsForAMomentumThatBeganBeforeItsTick() {
    let note = covered()
    let quoting = quote(of: note)
    let (source, recorder) = makeSource([quoting, Fix.event(bob, 90)], context: [note])
    let hold = FakeHold()
    hold.band = Set(ids([quoting]))
    source.growthHold = hold
    source.perform(.revealQuote(quoting.id))
    hold.decelerating = true
    let before = recorder.batches.count
    recorder.tick(source)
    #expect(since(before, recorder).allSatisfy { $0.heightChanges.isEmpty })
    #expect(quoteLayout(source, quoting) == .covered)
    #expect(source.changes.held.contains { $0.work.growth == quoting.id })
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    #expect(since(released, recorder).first?.heightChanges.keys.sorted() == ids([quoting]))
    #expect(quoteLayout(source, quoting) == .note(media: nil))
  }

  /// A repost of a quote: the note the reposted note quotes arriving, and its reveal, are declared changes of the
  /// repost's row.
  @Test func aQuoteInARepostedNoteDeclaresTheRepostsChanges() {
    let note = covered()
    let quoting = Fix.event(dave, 60, tags: [["q", note.id.hex]], content: "quoting")
    let shared = Fix.event(alice, 100, kind: 6, tags: [["e", quoting.id.hex], ["p", dave.hex]])
    let (source, recorder) = makeSource([shared], context: [quoting])
    #expect(quoteLayout(source, shared) == .small)
    var before = recorder.batches.count
    source.receive([note])
    recorder.tick(source)
    #expect(since(before, recorder).first?.heightChanges.keys.sorted() == ids([shared]))
    #expect(quoteLayout(source, shared) == .covered)
    before = recorder.batches.count
    source.perform(.revealQuote(shared.id))
    recorder.tick(source)
    #expect(since(before, recorder).first?.heightChanges.keys.sorted() == ids([shared]))
    #expect(quoteLayout(source, shared) == .note(media: nil))
  }

  /// A deletion removes a quoting post while its note's growth is held, its row on screen: the removal waits (R11) and
  /// the release batch measures the row, which keeps the small card it showed.
  @Test func aQuoteDeletedWhileItsNoteIsHeldIsMeasuredInTheReleaseBatch() {
    let quoted = Fix.event(carol, 50)
    let quoting = quote(of: quoted)
    let (source, recorder) = makeSource([quoting, Fix.event(bob, 90)])
    let hold = FakeHold()
    hold.band = Set(ids([quoting]))
    hold.onScreen = true
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.receive([quoted])
    recorder.tick(source)
    source.receive([Fix.deletion(alice, 200, of: [quoting.id])])
    recorder.tick(source)
    #expect(source.changes.held.contains { $0.work.growth == quoting.id })
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    let row = ids([quoting])[0]
    let batch = since(released, recorder).first
    #expect(batch?.heightChanges.keys.sorted() == [row] && batch?.updatedIDs.contains(row) == true)
    #expect(quoteLayout(source, quoting) == .small)
  }

  /// A relaunch restores a quoting post whose note is not stored yet: the restore keeps the row, and the note that
  /// arrives later is a declared change of that row, never a new restore.
  @Test func aRestoredQuoteKeepsItsRestoreWhenItsNoteArrives() {
    let quoted = Fix.event(carol, 50)
    let page = [Fix.event(bob, 300), quote(of: quoted, at: 200), Fix.event(bob, 100)]
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    let order = HomeOrder(createdAt: page[1].createdAt, id: page[1].id)
    source.restore(HomeRestore(saved: HomeSavedPosition(post: page[1].id, offset: -12, marker: nil), order: order))
    recorder.tick(source)
    let anchor = TimelineAnchor(rowID: ids([page[1]])[0], offset: -12)
    #expect(source.pendingRestore == anchor)
    let before = recorder.batches.count
    source.receive([quoted])
    recorder.tick(source)
    #expect(since(before, recorder).first?.heightChanges.keys.sorted() == ids([page[1]]))
    #expect(source.pendingRestore == anchor && source.pendingRestoreHolds)
    #expect(quoteLayout(source, page[1]) == .note(media: nil))
  }

  /// The quoted note's jobs go to the resolvers with the row's: its author line, then its media; its own quote is never
  /// looked up.
  @Test func theQuotedNotesOwnQuoteIsNeverLookedUp() throws {
    let nested = Fix.event(dave, 20)
    let quoted = Fix.event(carol, 50, tags: [["q", nested.id.hex]], content: "q")
    var home = HomeMaterializer(authors: [alice])
    let quoting = quote(of: quoted)
    _ = home.start([quoting], context: [quoted], cut: false)
    let post = try #require(home.post(quoting.id))
    #expect(HomeTimelineSource.noteHints(of: [post]).isEmpty)
    let jobs = post.resolveJobs(ready: { _, _ in false }, loadable: HomeTimelineSource.isLoadable)
    #expect(!jobs.contains(.note(nested.postName)))
  }
}
