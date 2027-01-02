import HomeTimeline
import NostrKit
import SyncCore
import TimelineRows

/// The mutes of a list (docs/spec.md, "Mutes"): the rules it was given last, and who judges by them.
public struct HomeMutes {
  public internal(set) var rules: MuteRules
  /// Reads and judges off the main actor (`HomeFeed.judge`, `ProfileFeed.judge`); `nil` when the store cannot be read.
  /// Without it a list takes only the verdicts its events come with.
  public var judge: (@MainActor (HomeMuteRequest) async -> HomeMuteAnswer?)?
  /// The rules as of now, for a pull to refresh: mutes end by time, and nothing else says so.
  public var atPull: (@MainActor () -> MuteRules)?
  /// The rules after a change on this device. Nobody is asked for anything: a pull does that, with `atPull`.
  public var current: (@MainActor () -> MuteRules)?
  var judging: Task<Void, Never>?

  init(rules: MuteRules) { self.rules = rules }
}

/// - A verdict comes with the events it is about, so a muted post never gets a row or a place in the unread count.
/// - New rules judge what the list holds again: a shown post dims at the height it has, one that waits to be shown is
///   left out at once.
/// - A pull to refresh takes the dimmed rows away, as removals the user asked for, and brings back what is no longer
///   muted, read from the store again: the list keeps no events.
extension HomeTimelineSource {
  /// The mutes changed. What shows dims once it was judged; it leaves, and posts come back, at the next pull.
  public func setMutes(_ rules: MuteRules) {
    follow(rules)
    // What loads on the profile of a person muted now, or for a hashtag, is one line each already. Only a pull ends
    // that.
    if mutesSubject { materializer.collapsesMuted = true }
    judgeHeld()
    lookForNew()
  }

  /// The user hid a post in this row. The row goes now, as after the account's own deletion; what else shows the post
  /// follows with the rules (`setMutes(_:)`). Those are the newest from here on, so nothing judged before brings the
  /// post back.
  func hide(_ note: EventID, in row: EventID) {
    if let rules = mutes.current?(), rules.version > mutes.rules.version { follow(rules) }
    let hidden = materializer.hid(note, in: row)
    resolved(hidden.changed)
    for id in hidden.leaving { leave(id, asked: true) }
  }

  /// The rules from now on. The line of a reply to somebody follows at once, at the height it has.
  private func follow(_ rules: MuteRules) {
    mutes.rules = rules
    resolved(materializer.mute(rules.people))
  }

  /// The timeline is about somebody else's Home, a hashtag, a list or a filter. While a person or a hashtag it names is
  /// muted, a muted post of it is one line, as in their own list. Call it before anything else.
  public func isAbout(_ subject: TimelineSubject) {
    self.subject = subject
    materializer.collapsesMuted = mutesSubject
  }

  /// The person whose profile or Home this list is on, or the hashtag it is of, is muted.
  private var mutesSubject: Bool {
    switch subject {
    case .home(let person): return mutes.rules.people.contains(person)
    case .hashtags(let hashtags): return hashtags.contains(where: mutes.rules.isMuted(hashtag:))
    // It names many people, or its owner, who need not be on it.
    case .list: return false
    case .filter(let filter):
      return filter.posts.authors?.contains(where: mutes.rules.people.contains) == true
        || filter.posts.tagValues["t"]?.contains(where: mutes.rules.isMuted(hashtag:)) == true
    case nil: break
    }
    if let hashtag = profile?.hashtag { return mutes.rules.isMuted(hashtag: hashtag) }
    return (profile?.row?.header.author ?? profile?.author).map(mutes.rules.people.contains) ?? false
  }

  /// The verdict that came with some events, as the materializer takes it: one by the rules the list has now replaces
  /// what was known of them, one by other rules (set while a read ran) does not. What looks like spam does not depend on
  /// the mutes.
  func ruling(_ verdict: HomeMuteVerdict?) -> Set<EventID>? {
    if let verdict { materializer.learn(verdict.spam) }
    guard let verdict, verdict.version != mutes.rules.version else { return verdict?.ids }
    materializer.presume(verdict.ids)
    return nil
  }

  /// Every read's events were taken with their verdict. One by other rules than the list has now: everything held is
  /// judged again. Here, for every read alike, not where each is made.
  func check(_ verdict: HomeMuteVerdict?) {
    guard let verdict else { return }
    // The posts it left out no longer count (`requestRangeCount()`).
    if !verdict.ids.isEmpty { unread.rangeTouched() }
    if verdict.version != mutes.rules.version { judgeHeld() }
  }

  private func judgeHeld() {
    mutes.judging?.cancel()
    mutes.judging = Task { [weak self] in await self?.judge(hidden: []) }
  }

  private func judge(hidden: [EventID]) async {
    guard !Task.isCancelled, let judge = mutes.judge else { return }
    let request = HomeMuteRequest(
      rules: mutes.rules, held: materializer.heldNotes, hidden: hidden, returnsMuted: materializer.collapsesMuted)
    guard let answer = await judge(request), request.rules.version == mutes.rules.version else { return }
    materializer.learn(answer.spam)
    let change = materializer.judged(answer.muted, among: answer.judged) { drawnPost($0) }
    for id in change.left { unread.leftUnshown(id) }
    resolved(change.changed)
    // Their counts leave the muted people out.
    spanTouched()
    unread.rangeTouched()
    if !answer.returning.isEmpty {
      receive(
        answer.returning, context: answer.context,
        muted: HomeMuteVerdict(ids: answer.muted, version: request.rules.version, spam: answer.spam))
    }
  }

  /// Posts whose content changed: their rows follow in the next tick, a change of layout declared.
  func resolved(_ posts: [EventID]) {
    guard !posts.isEmpty else { return }
    var update = HomeUpdate()
    update.resolved = posts
    pending.append(update)
  }

  /// The post a row draws now, which is behind the materializer's until a tick applied what changed.
  private func drawnPost(_ id: EventID) -> HomePost? {
    guard case .post(let post) = modelsByID[Self.rowID(id)]?.content else { return nil }
    return post
  }

  /// A pull to refresh: the list becomes what the mutes say now. A profile with two lists calls it for the one that is
  /// not shown; the one shown pulls (`refresh()`).
  public func pullMutes() async {
    if let rules = mutes.atPull?(), rules.version > mutes.rules.version { follow(rules) }
    // It judges everything, by the newest rules: again when they changed meanwhile, since only a pull judges what is
    // hidden.
    var judged: Int
    repeat {
      judged = mutes.rules.version
      mutes.judging?.cancel()
      if profile != nil || subject != nil { materializer.collapsesMuted = mutesSubject }
      await judge(hidden: materializer.hidden.keys.sorted())
    } while !Task.isCancelled && judged != mutes.rules.version
    settleMutes()
  }

  /// Everything as judged last: the muted rows leave (a momentum holds that, as every removal), cards and collapsed rows
  /// change their height, declared.
  func settleMutes() {
    let settled = materializer.settleMutes()
    resolved(settled.changed)
    for id in settled.leaving { leave(id, asked: true) }
  }

  /// Entries of Mentions that count no more: their rows go as those of deleted posts do.
  public func withdraw(_ entries: [EventID]) {
    let update = materializer.withdraw(entries)
    if !update.isEmpty { pending.append(update) }
  }

  /// The muted post `id` goes: at once when it has no row, else as a removal, which waits under R11 unless the user
  /// asked for it.
  func leave(_ id: EventID, asked: Bool) {
    let removal = HomeLateChange.remove(Self.rowID(id))
    unread.leftUnshown(id)
    if indexByID[Self.rowID(id)] == nil {
      materializer.removalApplied(id)
    } else if !changes.waitingLate.contains(where: { $0.change == removal }) {
      changes.waitLate(removal, request: nil, asked: asked, time: currentTime)
    }
  }
}
