import AstrenzaCore
import NostrKit

/// What a picture is for: it sizes the thumbnail and caps the download. While pictures wait for a tap (R7), every use
/// does: a box shows what the cache holds and downloads only after a tap on it (`ResolveScheduler.mayDownload(_:)`).
public enum ImageUse: Hashable, Sendable {
  /// An author's avatar (a small thumbnail).
  case avatar
  /// A NIP-30 custom emoji (a small thumbnail).
  case emoji
  /// The picture of a post's single media box.
  case media
  /// A picture in one cell of a post's media grid of two to four. A cell is at most half the box's width, so its
  /// thumbnail is smaller than a single box's.
  case mediaCell
  /// The picture of a link preview (in mobile data mode the tap on the card allows its page, and the resolver shell
  /// allows the picture when the read page names one).
  case preview
}

/// One thing a resolver fetches for the rows on screen and near it.
public enum ResolveJob: Hashable, Sendable {
  /// An author's newest kind 0, looked up on relays and written to the store (batched: `lookUpProfiles`).
  case profile(PublicKey)
  /// The same of somebody whose stored one was asked for long ago. The rows need nothing: it waits until nothing else is
  /// on its way.
  case freshProfile(PublicKey)
  /// Whether the NIP-05 address an author's kind 0 names points to their key.
  case nip05(PublicKey, address: NIP05Address)
  /// A picture by URL, for a use.
  case image(String, ImageUse)
  /// A link preview (Open Graph title and image) by URL.
  case preview(String)
  /// The size and the blurhash of the picture at a URL, ahead of it (batched: `lookUpFacts`). Only the user's own
  /// preview server is asked: without one nobody wants this job.
  case facts(String)
  /// A quoted or reposted note the store does not hold, looked up by id and written to the store (batched:
  /// `lookUpNotes`).
  case note(EventID)

  /// Jobs of one class share a concurrency limit.
  public enum Kind: Hashable, Sendable, CaseIterable {
    case profile, freshProfile, nip05, image, preview, facts, note
  }

  public var kind: Kind {
    switch self {
    case .profile: .profile
    case .freshProfile: .freshProfile
    case .nip05: .nip05
    case .image: .image
    case .preview: .preview
    case .facts: .facts
    case .note: .note
    }
  }

  public var checksAddress: Bool { kind == .nip05 }

  /// Where pictures wait for a tap it does not even start without one (R7): a link page, which only the network can
  /// read, and what is asked ahead of a picture. Pictures start, but take only what the cache holds (`ResolveScheduler.mayDownload(_:)`); a note's lookup
  /// starts in mobile data mode, on the open sessions only, until a tap allows the full plan.
  public var startsOnlyByTap: Bool {
    switch self {
    case .preview, .facts: true
    case .image, .profile, .freshProfile, .nip05, .note: false
    }
  }
}

/// When the resolvers fetch (decision 0002, "Resolvers"; plan 4.5 c): a sans-I/O machine (R1) that the resolver shell
/// feeds the rows' needs, the list's motion, mobile data mode and the ends of the jobs it started.
///
/// - Nothing starts while the list moves (a drag or a momentum): the rows the user flies past are not fetched, and a
///   fling stays smooth. In-flight jobs go on; what they bring changes content only (every part has a reserved box).
/// - At rest, the visible rows' jobs start first, then the jobs of the rows within a few screens (the window the shell
///   reports, in its order): those rows are resolved before they scroll into view.
/// - A new window replaces the wanted jobs; a job no longer wanted does not start (one already running finishes, and
///   its result is cached). A job that ended leaves the window, so it starts again only when a later window wants it.
/// - While pictures wait for a tap (R7), one takes only what the cache holds until the user taps its box
///   (`mayDownload(_:)`), and a link page starts only after the user tapped its card.
/// - Each kind has a concurrency limit. Profiles go out in batches of authors (one relay lookup per batch), notes in
///   batches of ids (one by-id lookup per batch; the notes a tap allowed in a batch of their own, which runs the full
///   plan in mobile data mode), and what the preview server knows of pictures in batches of their URLs.
/// - The stored profiles that are old are asked for again last: those of the people on screen, one small batch at a time,
///   and only while no other job runs.
/// - A job that failed is not started again before `retryAfterFailure` (a later window brings it back), unless the
///   user taps it. A job the shell refused (a download too large for its use, bytes that are not a picture, a picture
///   the cache does not hold while pictures wait) is not started again until the network allows something else or the
///   user taps it: asking again would bring the same answer.
public struct ResolveScheduler: Sendable {
  public struct Config: Hashable, Sendable {
    /// Jobs running at a time, by kind (a profile batch counts as one).
    public var limits: [ResolveJob.Kind: Int] = [
      .profile: 2, .nip05: 2, .image: 4, .preview: 2, .facts: 1, .note: 2,
    ]
    /// Authors in one profile lookup.
    public var profileBatch = 50
    /// Those in one that only asks again.
    public var freshProfileBatch = 20
    /// Notes in one by-id lookup.
    public var noteBatch = 50
    /// Pictures in one question to the preview server, which takes no more.
    public var factsBatch = 50
    public var retryAfterFailure: Interval = .minutes(5)

    public init() {}
  }

  public enum Input: Hashable, Sendable {
    /// The jobs the rows want now: the visible rows' first, then the rows' within a few screens, each in the order the
    /// shell gives (nearest the viewport first). Replaces the jobs wanted before.
    case window(visible: [ResolveJob], ahead: [ResolveJob])
    /// The list started (true) or stopped (false) moving: a drag, or a momentum.
    case moving(Bool)
    case network(ResolveNetwork)
    /// The user tapped a box whose load waits or failed: it starts first, on any network, even within the wait after a
    /// failure.
    case tapped(ResolveJob)
    /// A job ended. `succeeded` false: it is not started again before `retryAfterFailure`.
    case finished(ResolveJob, succeeded: Bool)
    /// A job ended, or did not start, with an answer that stays the same while the network does (`refused`).
    case refused(ResolveJob)
    /// A picture job that might not download (`mayDownload(_:)` when it started) found nothing in the cache. Judged
    /// now: a tap or a change of network while the cache was read lets it start again and download; else it is refused.
    case cacheMiss(ResolveJob)
    /// A profile lookup ended; `found` are the authors a relay answered about whose kind 0 is stored.
    case profilesFinished([PublicKey], found: Set<PublicKey>)
    /// A by-id lookup ended; `found` are the notes the store holds. The others (not found or failed) wait
    /// `retryAfterFailure`.
    case notesFinished([EventID], found: Set<EventID>)
    /// The preview server was asked about these; `found` are those it said all of. The others wait `retryAfterFailure`:
    /// their pictures are on their way and bring the same.
    case factsFinished([String], found: Set<String>)

    /// Mobile data mode on or off, without a preview server.
    public static func mobileData(_ on: Bool) -> Input { .network(ResolveNetwork(mobileData: on)) }
  }

  public enum Command: Hashable, Sendable {
    case start(ResolveJob)
    /// Look up these authors' kind 0 (one batch).
    case lookUpProfiles([PublicKey])
    /// Look up these notes by id (one batch). `tapped`: the user tapped their cards' load buttons, which allows the
    /// full plan in mobile data mode (R7).
    case lookUpNotes([EventID], tapped: Bool)
    /// Ask the preview server about these pictures (one batch).
    case lookUpFacts([String])
  }

  public let config: Config
  public private(set) var moving = false
  public private(set) var network = ResolveNetwork(mobileData: false)
  public var mobileData: Bool { network.mobileData }
  public private(set) var visible: [ResolveJob] = []
  public private(set) var ahead: [ResolveJob] = []
  /// Taps not started yet, in tap order.
  public private(set) var tapped: [ResolveJob] = []
  /// Jobs a tap allowed. They stay allowed when a later window wants them again, but for a link
  /// page: the tap was for one read of it, and once it is old the list wants it again without a tap.
  public private(set) var allowed: Set<ResolveJob> = []
  public private(set) var running: Set<ResolveJob> = []
  /// Profile batches running, each with its authors.
  public private(set) var profileBatches: [[PublicKey]] = []
  /// Note batches running, each with its notes.
  public private(set) var noteBatches: [[EventID]] = []
  private var factsBatches = 0
  /// Failed jobs, by the time they may start again.
  public private(set) var failedUntil: [ResolveJob: Instant] = [:]
  /// Jobs the shell refused, until the network changes or the user taps them.
  public private(set) var refused: Set<ResolveJob> = []
  /// Jobs that asked less than they may now when mobile data mode ended: they get no wait when they end.
  private var leftRestricted: Set<ResolveJob> = []

  public init(config: Config = Config()) {
    self.config = config
  }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    switch input {
    case .window(let visible, let ahead):
      self.visible = Self.unique(visible)
      let shown = Set(self.visible)
      self.ahead = Self.unique(ahead).filter { !shown.contains($0) }
    case .moving(let moving):
      self.moving = moving
    case .network(let new):
      setNetwork(new)
    case .tapped(let job):
      tap(job)
    case .finished, .refused, .cacheMiss, .profilesFinished, .notesFinished, .factsFinished:
      end(input, now: now)
    }
    return startable(now: now)
  }

  /// A job, or a batch of profiles or notes, ended.
  private mutating func end(_ input: Input, now: Instant) {
    switch input {
    case .finished(let job, let succeeded):
      ended(job, succeeded: succeeded, now: now)
    case .refused(let job):
      refuse(job, now: now)
    case .cacheMiss(let job):
      cacheMissed(job, now: now)
    case .profilesFinished(let authors, let found):
      profileBatches.removeFirst(authors)
      // Whichever of the two asked, the other would ask the same.
      for job in [ResolveJob.profile, ResolveJob.freshProfile] {
        batchEnded(authors.map(job), found: Set(found.map(job)), now: now)
      }
    case .notesFinished(let ids, let found):
      noteBatches.removeFirst(ids)
      batchEnded(ids.map(ResolveJob.note), found: Set(found.map(ResolveJob.note)), now: now)
    case .factsFinished(let pictures, let found):
      factsBatches -= 1
      batchEnded(pictures.map(ResolveJob.facts), found: Set(found.map(ResolveJob.facts)), now: now)
    case .window, .moving, .network, .tapped:
      return
    }
  }

  /// Each job of a batch ended: succeeded when its lookup found it.
  private mutating func batchEnded(_ jobs: [ResolveJob], found: Set<ResolveJob>, now: Instant) {
    for job in jobs { ended(job, succeeded: found.contains(job), now: now) }
  }

  /// Judged against the state now, not when the job started: a refusal decided at the start would keep a picture out
  /// in a mode where it may download, or lose the tap that came in while the cache was read (that tap stays in
  /// `tapped`, and the job starts again).
  private mutating func cacheMissed(_ job: ResolveJob, now: Instant) {
    guard mayDownload(job) else { return refuse(job, now: now) }
    running.remove(job)
    if allowed.contains(job), !tapped.contains(job) { tapped.append(job) }
  }

  /// A change lets every refused job start again: what was refused may be answered otherwise now. Leaving mobile data
  /// mode also ends the waits of what asked less there: a note's lookup asked only the open sessions, and a picture
  /// or a link page that did not wait for a tap only the preview server, never its own site. They ask again at the next
  /// window, also when the job of before ends after the change.
  private mutating func setNetwork(_ new: ResolveNetwork) {
    if new != network { refused.removeAll() }
    if network.mobileData, !new.mobileData {
      let picturesWaited = network.picturesWait
      func askedLess(_ job: ResolveJob) -> Bool {
        job.kind == .note || ((job.kind == .image || job.kind == .preview) && !picturesWaited)
      }
      failedUntil = failedUntil.filter { !askedLess($0.key) }
      leftRestricted.formUnion(running.filter { askedLess($0) && !allowed.contains($0) })
    }
    network = new
  }

  /// No retry time: once the network changes, it may start at once.
  private mutating func refuse(_ job: ResolveJob, now: Instant) {
    ended(job, succeeded: true, now: now)
    refused.insert(job)
  }

  private mutating func tap(_ job: ResolveJob) {
    allowed.insert(job)
    failedUntil[job] = nil
    refused.remove(job)
    if !tapped.contains(job) { tapped.append(job) }
  }

  /// A job that ended leaves the window it was wanted in: the shell's next window says whether it is still wanted
  /// (its result may have been evicted from memory since). A tap that came while it ran stays: when the job failed, it
  /// starts again at once, with what the tap allows (a card's automatic retry in mobile data mode asked only the open
  /// sessions; the tap runs the full plan).
  private mutating func ended(_ job: ResolveJob, succeeded: Bool, now: Instant) {
    running.remove(job)
    visible.removeAll { $0 == job }
    ahead.removeAll { $0 == job }
    if succeeded {
      tapped.removeAll { $0 == job }
      if job.startsOnlyByTap { allowed.remove(job) }
    }
    let restricted = leftRestricted.remove(job) != nil
    failedUntil[job] = succeeded || restricted || tapped.contains(job) ? nil : now + config.retryAfterFailure
  }

  /// The jobs to start now, in priority order, within the limits.
  private mutating func startable(now: Instant) -> [Command] {
    guard !moving else { return [] }
    failedUntil = failedUntil.filter { $0.value > now }
    var commands: [Command] = []
    var authors: [PublicKey] = []
    var notes: [EventID] = []
    var pictures: [String] = []
    var started: Set<ResolveJob> = []
    for job in tapped + visible + ahead where canStart(job) {
      switch job {
      case .profile(let author): authors.append(author)
      case .freshProfile: continue
      case .note(let id): notes.append(id)
      case .facts(let url): pictures.append(url)
      default:
        guard count(job.kind) < limit(job.kind) else { continue }
        commands.append(.start(job))
      }
      running.insert(job)
      started.insert(job)
    }
    for batch in batches(
      authors, size: config.profileBatch, room: limit(.profile) - profileBatches.count, ResolveJob.profile)
    {
      profileBatches.append(batch)
      commands.append(.lookUpProfiles(batch))
    }
    for batch in batches(pictures, size: config.factsBatch, room: limit(.facts) - factsBatches, ResolveJob.facts) {
      factsBatches += 1
      commands.append(.lookUpFacts(batch))
    }
    commands += noteLookups(notes)
    // Only what this pass started leaves `tapped`: a tap on a job already running waits for its end.
    tapped.removeAll { started.contains($0) && running.contains($0) }
    return commands.isEmpty && running.isEmpty ? freshProfiles() : commands
  }

  /// The next people on screen whose stored profile is old.
  private mutating func freshProfiles() -> [Command] {
    let old = visible.filter(canStart).compactMap { if case .freshProfile(let author) = $0 { author } else { nil } }
    let batch = Array(old.prefix(config.freshProfileBatch))
    guard !batch.isEmpty else { return [] }
    running.formUnion(batch.map(ResolveJob.freshProfile))
    profileBatches.append(batch)
    return [.lookUpProfiles(batch)]
  }

  /// The notes a tap allowed go first, in batches of their own: in mobile data mode only they run the full plan.
  private mutating func noteLookups(_ notes: [EventID]) -> [Command] {
    let allowedNotes = notes.filter { mobileData && allowed.contains(.note($0)) }
    var commands: [Command] = []
    for (ids, full) in [(allowedNotes, true), (notes.filter { !allowedNotes.contains($0) }, false)] {
      for batch in batches(ids, size: config.noteBatch, room: limit(.note) - noteBatches.count, ResolveJob.note) {
        noteBatches.append(batch)
        commands.append(.lookUpNotes(batch, tapped: full))
      }
    }
    return commands
  }

  /// The batches of `items` that fit in `room` more batches; the items beyond them are not running and wait for a
  /// batch to end.
  private mutating func batches<Item>(
    _ items: [Item], size: Int, room: Int, _ job: (Item) -> ResolveJob
  ) -> [[Item]] {
    var batches: [[Item]] = []
    var queued = items[...]
    while !queued.isEmpty {
      let batch = Array(queued.prefix(size))
      queued = queued.dropFirst(batch.count)
      guard batches.count < room else {
        for item in batch { running.remove(job(item)) }
        continue
      }
      batches.append(batch)
    }
    return batches
  }

  /// Whether a started picture job may download what the cache does not hold: not while pictures wait, before the user
  /// tapped its box (R7). Read when the job starts.
  public func mayDownload(_ job: ResolveJob) -> Bool {
    !network.picturesWait || allowed.contains(job)
  }

  private func canStart(_ job: ResolveJob) -> Bool {
    guard !running.contains(job), failedUntil[job] == nil, !refused.contains(job) else { return false }
    return !(network.picturesWait && job.startsOnlyByTap && !allowed.contains(job))
  }

  private func count(_ kind: ResolveJob.Kind) -> Int {
    switch kind {
    case .profile: profileBatches.count
    case .note: noteBatches.count
    case .facts: factsBatches
    default: running.lazy.filter { $0.kind == kind }.count
    }
  }

  private func limit(_ kind: ResolveJob.Kind) -> Int { config.limits[kind] ?? 1 }

  private static func unique(_ jobs: [ResolveJob]) -> [ResolveJob] {
    var seen = Set<ResolveJob>()
    return jobs.filter { seen.insert($0).inserted }
  }
}

extension Array where Element: Equatable {
  /// Removes the first element equal to `element`, if any.
  fileprivate mutating func removeFirst(_ element: Element) {
    if let index = firstIndex(of: element) { remove(at: index) }
  }
}
