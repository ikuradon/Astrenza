import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import ResolverCore

/// Throwaway identities (R12).
private let authors = (0..<120).map { TestSigner(label: "resolver-author-\($0)").publicKey }

private func image(_ index: Int, _ use: ImageUse = .avatar) -> ResolveJob {
  .image("https://example.com/\(index).png", use)
}

/// Ids of throwaway notes.
private func notes(_ count: Int) -> [EventID] {
  (0..<count).map { TestSigner(label: "resolver-note").sign(createdAt: 10, kind: 1, content: "note \($0)").id }
}

private func started(_ commands: [ResolveScheduler.Command]) -> [ResolveJob] {
  commands.compactMap {
    if case .start(let job) = $0 { return job }
    return nil
  }
}

struct ResolveSchedulerTests {
  let now = Instant.seconds(100)

  @Test func visibleJobsStartBeforeTheRowsAheadWithinTheLimit() {
    var scheduler = ResolveScheduler()
    let commands = scheduler.handle(
      .window(visible: [image(1), image(2)], ahead: [image(3), image(4), image(5)]), now: now)
    #expect(started(commands) == [image(1), image(2), image(3), image(4)])
    let next = scheduler.handle(.finished(image(1), succeeded: true), now: now)
    #expect(started(next) == [image(5)])
  }

  @Test func nothingStartsWhileTheListMovesAndTheWantedJobsStartWhenItStops() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.moving(true), now: now)
    #expect(scheduler.handle(.window(visible: [image(1)], ahead: [image(2)]), now: now).isEmpty)
    // A window reported during the momentum replaces the one before it.
    #expect(scheduler.handle(.window(visible: [image(3)], ahead: []), now: now).isEmpty)
    #expect(started(scheduler.handle(.moving(false), now: now)) == [image(3)])
  }

  @Test func aJobNoLongerWantedDoesNotStart() {
    var config = ResolveScheduler.Config()
    config.limits[.image] = 1
    var scheduler = ResolveScheduler(config: config)
    _ = scheduler.handle(.window(visible: [image(1)], ahead: [image(2)]), now: now)
    _ = scheduler.handle(.window(visible: [image(3)], ahead: []), now: now)
    #expect(started(scheduler.handle(.finished(image(1), succeeded: true), now: now)) == [image(3)])
  }

  @Test func aFailedJobWaitsBeforeItIsTriedAgain() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.window(visible: [image(1)], ahead: []), now: now)
    #expect(started(scheduler.handle(.finished(image(1), succeeded: false), now: now)).isEmpty)
    let window = ResolveScheduler.Input.window(visible: [image(1)], ahead: [])
    #expect(started(scheduler.handle(window, now: now + .minutes(4))).isEmpty)
    #expect(started(scheduler.handle(window, now: now + .minutes(5))) == [image(1)])
  }

  /// A refusal (too large for its use, not a picture, not in the cache in mobile data mode) would come back the same: no
  /// window and no wait asks again; a change of mobile data mode or a tap does.
  @Test func aRefusedJobStartsAgainOnlyWhenTheModeChangesOrItIsTapped() {
    var scheduler = ResolveScheduler()
    let window = ResolveScheduler.Input.window(visible: [image(1), image(2, .emoji)], ahead: [])
    _ = scheduler.handle(window, now: now)
    _ = scheduler.handle(.refused(image(1)), now: now)
    _ = scheduler.handle(.refused(image(2, .emoji)), now: now)
    #expect(started(scheduler.handle(window, now: now + .hours(1))).isEmpty)
    #expect(started(scheduler.handle(.mobileData(false), now: now + .hours(1))).isEmpty, "the mode did not change")
    #expect(started(scheduler.handle(.tapped(image(1)), now: now + .hours(1))) == [image(1)])
    _ = scheduler.handle(.refused(image(1)), now: now + .hours(1))
    // The window still wants the emoji: the change starts it at once, and the next window brings the avatar back.
    #expect(started(scheduler.handle(.mobileData(true), now: now + .hours(1))) == [image(2, .emoji)])
    #expect(started(scheduler.handle(window, now: now + .hours(1))) == [image(1)])
  }

  /// R7: avatars and emoji start in mobile data mode, to show what the cache holds, but download only after a tap; out
  /// of it everything may download.
  @Test func inMobileDataModeAPictureDownloadsOnlyAfterATap() {
    var scheduler = ResolveScheduler()
    #expect(scheduler.mayDownload(image(1)) && scheduler.mayDownload(image(2, .emoji)))
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1), image(2, .emoji)], ahead: [])
    #expect(started(scheduler.handle(window, now: now)) == [image(1), image(2, .emoji)])
    #expect(!scheduler.mayDownload(image(1)) && !scheduler.mayDownload(image(2, .emoji)))
    _ = scheduler.handle(.refused(image(1)), now: now)
    #expect(started(scheduler.handle(.tapped(image(1)), now: now)) == [image(1)])
    #expect(scheduler.mayDownload(image(1)) && !scheduler.mayDownload(image(2, .emoji)))
    _ = scheduler.handle(.mobileData(false), now: now)
    #expect(scheduler.mayDownload(image(2, .emoji)))
  }

  /// A cache-only read that ends after the mode changed to Wi-Fi is judged by the mode now: the job starts again, to
  /// download, instead of being refused in a mode where it may download.
  @Test func aCacheMissAfterTheModeChangedStartsTheJobAgain() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1)], ahead: [])
    #expect(started(scheduler.handle(window, now: now)) == [image(1)])
    #expect(started(scheduler.handle(.mobileData(false), now: now)).isEmpty, "it is still reading the cache")
    #expect(started(scheduler.handle(.cacheMiss(image(1)), now: now)) == [image(1)])
    #expect(scheduler.mayDownload(image(1)) && scheduler.refused.isEmpty)
  }

  /// A tap that arrives while the cache-only read runs is not lost: the miss starts the job again, to download, even
  /// when a later window no longer lists it.
  @Test func aCacheMissAfterATapStartsTheJobAgain() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.mobileData(true), now: now)
    #expect(started(scheduler.handle(.window(visible: [image(1)], ahead: []), now: now)) == [image(1)])
    #expect(started(scheduler.handle(.tapped(image(1)), now: now)).isEmpty, "it is still reading the cache")
    _ = scheduler.handle(.window(visible: [image(2)], ahead: []), now: now)
    _ = scheduler.handle(.refused(image(2)), now: now)
    #expect(started(scheduler.handle(.cacheMiss(image(1)), now: now)) == [image(1)])
    #expect(scheduler.mayDownload(image(1)) && !scheduler.refused.contains(image(1)))
  }

  /// A miss with nothing changed is refused like any refusal: no window asks again until the mode changes or a tap.
  @Test func aCacheMissWithNothingChangedIsRefused() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1)], ahead: [])
    _ = scheduler.handle(window, now: now)
    #expect(started(scheduler.handle(.cacheMiss(image(1)), now: now)).isEmpty)
    #expect(scheduler.refused == [image(1)])
    #expect(started(scheduler.handle(window, now: now + .hours(1))).isEmpty)
  }

  /// R7: in mobile data mode every picture starts, to show what the cache holds, but none may download before a tap;
  /// a link page, which only the network can read, does not start before a tap on its card.
  @Test func mobileDataModeReadsLinkPagesOnlyAfterATapAndPicturesFromTheCache() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.mobileData(true), now: now)
    let media = image(1, .media)
    let preview = ResolveJob.preview("https://example.com/page")
    let previewImage = image(2, .preview)
    let pictures = [media, previewImage, image(3), image(4, .emoji)]
    let commands = scheduler.handle(
      .window(visible: [media, preview, previewImage, image(3), image(4, .emoji)], ahead: []), now: now)
    #expect(started(commands) == pictures)
    #expect(pictures.allSatisfy { !scheduler.mayDownload($0) })
    _ = scheduler.handle(.tapped(image(5, .mediaCell)), now: now)
    #expect(scheduler.mayDownload(image(5, .mediaCell)))
    #expect(started(scheduler.handle(.tapped(preview), now: now)) == [preview])
    // The tap allows the job for good: a later window that wants it again does not hold it back.
    _ = scheduler.handle(.finished(preview, succeeded: false), now: now)
    let later = scheduler.handle(.window(visible: [preview], ahead: []), now: now + .minutes(6))
    #expect(started(later) == [preview])
  }

  /// The wait after a failure is for the window's own retries; a user who taps again asks now.
  @Test func aTapAfterAFailureStartsAtOnce() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.mobileData(true), now: now)
    let media = image(1, .media)
    #expect(started(scheduler.handle(.tapped(media), now: now)) == [media])
    _ = scheduler.handle(.finished(media, succeeded: false), now: now)
    #expect(started(scheduler.handle(.tapped(media), now: now + .seconds(8))) == [media])
  }

  @Test func aTapStartsFirst() {
    var config = ResolveScheduler.Config()
    config.limits[.image] = 1
    var scheduler = ResolveScheduler(config: config)
    _ = scheduler.handle(.mobileData(true), now: now)
    _ = scheduler.handle(.window(visible: [image(1)], ahead: []), now: now)
    _ = scheduler.handle(.finished(image(1), succeeded: true), now: now)
    _ = scheduler.handle(.window(visible: [image(2), image(3, .media)], ahead: []), now: now)
    let commands = scheduler.handle(.tapped(image(3, .media)), now: now)
    #expect(started(commands).isEmpty)
    #expect(started(scheduler.handle(.finished(image(2), succeeded: true), now: now)) == [image(3, .media)])
  }

  @Test func profilesGoOutInBatchesWithinTheLimit() {
    var config = ResolveScheduler.Config()
    config.profileBatch = 50
    config.limits[.profile] = 2
    var scheduler = ResolveScheduler(config: config)
    let jobs = authors.map(ResolveJob.profile)
    let commands = scheduler.handle(
      .window(visible: Array(jobs.prefix(10)), ahead: Array(jobs.dropFirst(10))), now: now)
    #expect(commands == [.lookUpProfiles(Array(authors[0..<50])), .lookUpProfiles(Array(authors[50..<100]))])
    let found = Set(authors[0..<40])
    let next = scheduler.handle(.profilesFinished(Array(authors[0..<50]), found: found), now: now)
    #expect(next == [.lookUpProfiles(Array(authors[100..<120]))])
    // The authors the lookup did not find wait before they are asked again (here with a batch free).
    _ = scheduler.handle(.profilesFinished(Array(authors[50..<100]), found: Set(authors[50..<100])), now: now)
    let window = ResolveScheduler.Input.window(visible: Array(jobs[40..<50]), ahead: [])
    #expect(scheduler.handle(window, now: now).isEmpty)
    #expect(scheduler.handle(window, now: now + .minutes(5)) == [.lookUpProfiles(Array(authors[40..<50]))])
  }

  /// Notes go out in batches of ids, two batches at once, like profiles; the ids past them wait for a batch to end.
  @Test func notesGoOutInBatchesWithinTheLimit() {
    var config = ResolveScheduler.Config()
    config.noteBatch = 2
    var scheduler = ResolveScheduler(config: config)
    let ids = notes(5)
    let commands = scheduler.handle(.window(visible: ids.map(ResolveJob.note), ahead: []), now: now)
    #expect(
      commands == [.lookUpNotes(Array(ids[0..<2]), tapped: false), .lookUpNotes(Array(ids[2..<4]), tapped: false)])
    #expect(!scheduler.running.contains(.note(ids[4])))
    let next = scheduler.handle(.notesFinished(Array(ids[0..<2]), found: Set(ids[0..<2])), now: now)
    #expect(next == [.lookUpNotes([ids[4]], tapped: false)])
  }

  /// Nothing starts while the list moves; a lookup that ended without its note (not found or failed) waits the retry
  /// time, then a later window asks again.
  @Test func aNoteWaitsForRestAndAfterALookupWithoutIt() {
    var scheduler = ResolveScheduler()
    let ids = notes(2)
    let window = ResolveScheduler.Input.window(visible: ids.map(ResolveJob.note), ahead: [])
    _ = scheduler.handle(.moving(true), now: now)
    #expect(scheduler.handle(window, now: now).isEmpty)
    #expect(scheduler.handle(.moving(false), now: now) == [.lookUpNotes(ids, tapped: false)])
    #expect(scheduler.handle(.notesFinished(ids, found: [ids[0]]), now: now).isEmpty)
    #expect(Array(scheduler.failedUntil.keys) == [.note(ids[1])])
    // The found note's card wants no lookup any more.
    let missing = ResolveScheduler.Input.window(visible: [.note(ids[1])], ahead: [])
    #expect(scheduler.handle(missing, now: now + .minutes(4)).isEmpty)
    #expect(scheduler.handle(missing, now: now + .minutes(5)) == [.lookUpNotes([ids[1]], tapped: false)])
  }

  /// R7: in mobile data mode a note's lookup starts on its own (the sync then asks open sessions only); a tap on its
  /// card starts it at once, within the wait, in a batch of its own that runs the full plan, also when a later window
  /// asks again.
  @Test func aTappedNoteInMobileDataModeGoesInABatchOfItsOwn() {
    var scheduler = ResolveScheduler()
    let ids = notes(2)
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: ids.map(ResolveJob.note), ahead: [])
    #expect(scheduler.handle(window, now: now) == [.lookUpNotes(ids, tapped: false)])
    _ = scheduler.handle(.notesFinished(ids, found: []), now: now)
    #expect(scheduler.handle(.tapped(.note(ids[1])), now: now) == [.lookUpNotes([ids[1]], tapped: true)])
    _ = scheduler.handle(.notesFinished([ids[1]], found: []), now: now)
    let later = now + .minutes(5)
    #expect(
      scheduler.handle(window, now: later) == [
        .lookUpNotes([ids[1]], tapped: true), .lookUpNotes([ids[0]], tapped: false),
      ])
  }

  /// A tap during the card's own retry in mobile data mode is kept: when that lookup, which asked only the open
  /// sessions, ends without the note, the tap runs the full plan at once.
  @Test func aTapDuringTheCardsRetryRunsTheFullPlanWhenTheRetryEnds() {
    var scheduler = ResolveScheduler()
    let id = notes(1)[0]
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: [.note(id)], ahead: [])
    #expect(scheduler.handle(window, now: now) == [.lookUpNotes([id], tapped: false)])
    _ = scheduler.handle(.notesFinished([id], found: []), now: now)
    let later = now + .minutes(5)
    #expect(scheduler.handle(window, now: later) == [.lookUpNotes([id], tapped: false)])
    #expect(scheduler.handle(.tapped(.note(id)), now: later).isEmpty)
    #expect(scheduler.handle(.notesFinished([id], found: []), now: later) == [.lookUpNotes([id], tapped: true)])
    _ = scheduler.handle(.notesFinished([id], found: []), now: later)
    #expect(scheduler.handle(window, now: later).isEmpty, "a failed tapped lookup waits like any other")
  }

  /// A tap during a lookup that then finds the note is spent: nothing starts again.
  @Test func aTapDuringALookupThatFindsTheNoteStartsNothing() {
    var scheduler = ResolveScheduler()
    let id = notes(1)[0]
    _ = scheduler.handle(.mobileData(true), now: now)
    _ = scheduler.handle(.window(visible: [.note(id)], ahead: []), now: now)
    #expect(scheduler.handle(.tapped(.note(id)), now: now).isEmpty)
    #expect(scheduler.handle(.notesFinished([id], found: [id]), now: now).isEmpty)
    #expect(scheduler.handle(.window(visible: [], ahead: []), now: now).isEmpty)
  }

  /// Leaving mobile data mode ends a note's wait: its lookup asked only the open sessions, so the card asks with the
  /// full plan at the next window. Other jobs keep theirs.
  @Test func leavingMobileDataModeEndsTheNotesWaits() {
    var scheduler = ResolveScheduler()
    let id = notes(1)[0]
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: [.note(id), image(1)], ahead: [])
    #expect(scheduler.handle(window, now: now).contains(.lookUpNotes([id], tapped: false)))
    _ = scheduler.handle(.notesFinished([id], found: []), now: now)
    _ = scheduler.handle(.finished(image(1), succeeded: false), now: now)
    #expect(scheduler.handle(.mobileData(false), now: now).isEmpty)
    #expect(scheduler.handle(window, now: now) == [.lookUpNotes([id], tapped: false)])
  }

  /// Leaving mobile data mode while a card's restricted lookup runs: that lookup ends without the note and sets no
  /// wait, so the next window asks with the full plan.
  @Test func aRestrictedLookupEndingAfterMobileDataModeEndedSetsNoWait() {
    var scheduler = ResolveScheduler()
    let id = notes(1)[0]
    _ = scheduler.handle(.mobileData(true), now: now)
    let window = ResolveScheduler.Input.window(visible: [.note(id)], ahead: [])
    #expect(scheduler.handle(window, now: now) == [.lookUpNotes([id], tapped: false)])
    #expect(scheduler.handle(.mobileData(false), now: now).isEmpty)
    _ = scheduler.handle(.notesFinished([id], found: []), now: now)
    #expect(scheduler.handle(window, now: now) == [.lookUpNotes([id], tapped: false)])
    _ = scheduler.handle(.notesFinished([id], found: []), now: now)
    #expect(scheduler.handle(window, now: now).isEmpty, "a full-plan lookup that fails waits")
  }

  /// A tap on a note while both note batches run is kept: it starts, with the full plan, when a batch ends, also when
  /// the row left the window.
  @Test func aTapWhileBothNoteBatchesRunIsKept() {
    var scheduler = ResolveScheduler()
    let ids = notes(101)
    let tappedNote = ids[100]
    _ = scheduler.handle(.mobileData(true), now: now)
    let full = scheduler.handle(.window(visible: ids.prefix(100).map(ResolveJob.note), ahead: []), now: now)
    #expect(full.count == 2)
    #expect(scheduler.handle(.tapped(.note(tappedNote)), now: now).isEmpty)
    _ = scheduler.handle(.window(visible: [], ahead: []), now: now)
    let first = Array(ids.prefix(50))
    #expect(
      scheduler.handle(.notesFinished(first, found: Set(first)), now: now) == [
        .lookUpNotes([tappedNote], tapped: true)
      ])
  }

  @Test func aJobWantedTwiceStartsOnce() {
    var scheduler = ResolveScheduler()
    let commands = scheduler.handle(.window(visible: [image(1), image(1)], ahead: [image(1)]), now: now)
    #expect(started(commands) == [image(1)])
    #expect(started(scheduler.handle(.window(visible: [image(1)], ahead: []), now: now)).isEmpty)
  }
}

extension ResolveSchedulerTests {
  /// Old profiles are asked for again once nothing else is on its way, a small group at a time, and only those of the
  /// people on screen. One nobody answered about waits like any job that failed.
  @Test func oldProfilesAreAskedForAgainWhenThereIsNothingElseToDo() {
    var scheduler = ResolveScheduler()
    let old = Array(authors.prefix(25))
    let visible = old.map(ResolveJob.freshProfile) + [image(1)]
    _ = scheduler.handle(.moving(true), now: now)
    let window = ResolveScheduler.Input.window(visible: visible, ahead: [.freshProfile(authors[30])])
    #expect(scheduler.handle(window, now: now).isEmpty)
    #expect(scheduler.handle(.moving(false), now: now) == [.start(image(1))])
    let first = scheduler.handle(.finished(image(1), succeeded: true), now: now)
    #expect(first == [.lookUpProfiles(Array(old[..<20]))])
    // A post that comes on screen meanwhile is not kept waiting.
    let next = scheduler.handle(
      .window(visible: visible.dropLast() + [.profile(authors[40])], ahead: []), now: now)
    #expect(next == [.lookUpProfiles([authors[40]])])
    #expect(scheduler.handle(.profilesFinished(Array(old[..<20]), found: Set(old[..<19])), now: now).isEmpty)
    let last = scheduler.handle(.profilesFinished([authors[40]], found: [authors[40]]), now: now)
    #expect(last == [.lookUpProfiles(Array(old[20...]))])
    #expect(scheduler.handle(.profilesFinished(Array(old[20...]), found: Set(old[20...])), now: now).isEmpty)
    let unanswered = ResolveScheduler.Input.window(visible: [.freshProfile(old[19])], ahead: [])
    #expect(scheduler.handle(unanswered, now: now + .minutes(4)).isEmpty)
    #expect(scheduler.handle(unanswered, now: now + .minutes(5)) == [.lookUpProfiles([old[19]])])
  }
}

struct NIP05VerdictsTests {
  let key = NIP05Verdicts.Key(author: authors[0], address: NIP05Address.valid("alice@example.com"))

  @Test func aVerdictHoldsUntilItExpires() {
    var verdicts = NIP05Verdicts()
    let now = Instant.seconds(10)
    verdicts.record(.verified, for: key, now: now)
    #expect(verdicts.verdict(key, now: now + .hours(23)) == .verified)
    #expect(verdicts.verdict(key, now: now + .hours(24)) == nil)
    verdicts.record(.notVerified, for: key, now: now)
    #expect(verdicts.verdict(key, now: now + .minutes(59)) == .notVerified)
    #expect(verdicts.verdict(key, now: now + .hours(1)) == nil)
  }

  @Test func theVerdictIsPerAuthorAndAddress() {
    var verdicts = NIP05Verdicts()
    verdicts.record(.verified, for: key, now: .zero)
    let other = NIP05Verdicts.Key(author: authors[1], address: key.address)
    let otherAddress = NIP05Verdicts.Key(author: authors[0], address: NIP05Address.valid("bob@example.com"))
    #expect(verdicts.verdict(other, now: .zero) == nil)
    #expect(verdicts.verdict(otherAddress, now: .zero) == nil)
  }

  @Test func pastItsCapacityTheVerdictExpiringFirstGoes() {
    var verdicts = NIP05Verdicts(capacity: 2)
    let keys = (0..<3).map { NIP05Verdicts.Key(author: authors[$0], address: key.address) }
    verdicts.record(.verified, for: keys[0], now: .seconds(2))
    verdicts.record(.notVerified, for: keys[1], now: .seconds(1))
    verdicts.record(.verified, for: keys[2], now: .seconds(3))
    #expect(verdicts.count == 2)
    #expect(verdicts.verdict(keys[1], now: .seconds(3)) == nil)
    #expect(verdicts.verdict(keys[0], now: .seconds(3)) == .verified)
  }
}
