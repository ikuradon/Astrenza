import AstrenzaCore
import NostrKit

/// What a picture is for: it decides what mobile data mode does with it before a tap (R7).
public enum ImageUse: Hashable, Sendable {
  /// An author's avatar (a small thumbnail; mobile data mode shows it from the cache and downloads it after a tap).
  case avatar
  /// A NIP-30 custom emoji (a small thumbnail; mobile data mode shows it from the cache and downloads it after a tap).
  case emoji
  /// The picture of a post's single media box (waits for a tap in mobile data mode).
  case media
  /// A picture in one cell of a post's media grid of two to four (waits for a tap in mobile data mode). A cell is at
  /// most half the box's width, so its thumbnail is smaller than a single box's.
  case mediaCell
  /// The picture of a link preview (waits for a tap in mobile data mode: the tap on the card allows its preview, and the
  /// resolver shell allows the picture when the read preview names one).
  case preview
}

/// One thing a resolver fetches for the rows on screen and near it.
public enum ResolveJob: Hashable, Sendable {
  /// An author's newest kind 0, looked up on relays and written to the store (batched: `lookUpProfiles`).
  case profile(PublicKey)
  /// The NIP-05 address an author's kind 0 names, verified for the badge.
  case nip05(PublicKey, address: NIP05Address)
  /// A picture by URL, for a use.
  case image(String, ImageUse)
  /// A link preview (Open Graph title and image) by URL.
  case preview(String)

  /// Jobs of one class share a concurrency limit.
  public enum Kind: Hashable, Sendable, CaseIterable {
    case profile, nip05, image, preview
  }

  public var kind: Kind {
    switch self {
    case .profile: .profile
    case .nip05: .nip05
    case .image: .image
    case .preview: .preview
    }
  }

  /// Mobile data mode does not start it without a tap (R7): media pictures and link previews. Avatars and emoji start,
  /// but take only what the cache holds (`ResolveScheduler.mayDownload(_:)`).
  public var waitsForTapOnMobileData: Bool {
    switch self {
    case .image(_, .media), .image(_, .mediaCell), .image(_, .preview), .preview: true
    case .image, .profile, .nip05: false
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
/// - Mobile data mode (R7) starts media pictures and link previews only after the user tapped their box, and lets an
///   avatar or an emoji take only what the cache holds until the user taps it (`mayDownload(_:)`).
/// - Each kind has a concurrency limit. Profiles go out in batches of authors (one relay lookup per batch).
/// - A job that failed is not started again before `retryAfterFailure` (a later window brings it back), unless the
///   user taps it. A job the shell refused (a download too large for its use, bytes that are not a picture, a picture
///   the cache does not hold in mobile data mode) is not started again until mobile data mode changes or the user taps
///   it: asking again would bring the same answer.
public struct ResolveScheduler: Sendable {
  public struct Config: Hashable, Sendable {
    /// Jobs running at a time, by kind (a profile batch counts as one).
    public var limits: [ResolveJob.Kind: Int] = [.profile: 2, .nip05: 2, .image: 4, .preview: 2]
    /// Authors in one profile lookup.
    public var profileBatch = 50
    public var retryAfterFailure: Interval = .minutes(5)

    public init() {}
  }

  public enum Input: Hashable, Sendable {
    /// The jobs the rows want now: the visible rows' first, then the rows' within a few screens, each in the order the
    /// shell gives (nearest the viewport first). Replaces the jobs wanted before.
    case window(visible: [ResolveJob], ahead: [ResolveJob])
    /// The list started (true) or stopped (false) moving: a drag, or a momentum.
    case moving(Bool)
    case mobileData(Bool)
    /// The user tapped a box whose load waits in mobile data mode: it starts first, in any mode, even within the wait
    /// after a failure.
    case tapped(ResolveJob)
    /// A job ended. `succeeded` false: it is not started again before `retryAfterFailure`.
    case finished(ResolveJob, succeeded: Bool)
    /// A job ended, or did not start, with an answer that stays the same while the mode does (`refused`).
    case refused(ResolveJob)
    /// A picture job that might not download (`mayDownload(_:)` when it started) found nothing in the cache. Judged
    /// now: a tap or a change of mode while the cache was read lets it start again and download; else it is refused.
    case cacheMiss(ResolveJob)
    /// A profile lookup ended; `found` are the authors whose kind 0 it stored.
    case profilesFinished([PublicKey], found: Set<PublicKey>)
  }

  public enum Command: Hashable, Sendable {
    case start(ResolveJob)
    /// Look up these authors' kind 0 (one batch).
    case lookUpProfiles([PublicKey])
  }

  public let config: Config
  public private(set) var moving = false
  public private(set) var mobileData = false
  public private(set) var visible: [ResolveJob] = []
  public private(set) var ahead: [ResolveJob] = []
  /// Taps not started yet, in tap order.
  public private(set) var tapped: [ResolveJob] = []
  /// Jobs a tap allowed in mobile data mode (they stay allowed when a later window wants them again).
  public private(set) var allowed: Set<ResolveJob> = []
  public private(set) var running: Set<ResolveJob> = []
  /// Profile batches running, each with its authors.
  public private(set) var profileBatches: [[PublicKey]] = []
  /// Failed jobs, by the time they may start again.
  public private(set) var failedUntil: [ResolveJob: Instant] = [:]
  /// Jobs the shell refused, until mobile data mode changes or the user taps them.
  public private(set) var refused: Set<ResolveJob> = []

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
    case .mobileData(let on):
      setMobileData(on)
    case .tapped(let job):
      tap(job)
    case .finished(let job, let succeeded):
      ended(job, succeeded: succeeded, now: now)
    case .refused(let job):
      refuse(job, now: now)
    case .cacheMiss(let job):
      cacheMissed(job, now: now)
    case .profilesFinished(let authors, let found):
      if let index = profileBatches.firstIndex(of: authors) { profileBatches.remove(at: index) }
      for author in authors { ended(.profile(author), succeeded: found.contains(author), now: now) }
    }
    return startable(now: now)
  }

  /// Judged against the state now, not when the job started: a refusal decided at the start would keep a picture out
  /// in a mode where it may download, or lose the tap that came in while the cache was read (a tap on a running job
  /// leaves `tapped` at once, so the miss queues it again).
  private mutating func cacheMissed(_ job: ResolveJob, now: Instant) {
    guard mayDownload(job) else { return refuse(job, now: now) }
    running.remove(job)
    if allowed.contains(job), !tapped.contains(job) { tapped.append(job) }
  }

  /// A change of mode lets every refused job start again: what was refused may be answered otherwise now.
  private mutating func setMobileData(_ on: Bool) {
    if on != mobileData { refused.removeAll() }
    mobileData = on
  }

  /// No retry time: once the mode changes, it may start at once.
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
  /// (its result may have been evicted from memory since).
  private mutating func ended(_ job: ResolveJob, succeeded: Bool, now: Instant) {
    running.remove(job)
    visible.removeAll { $0 == job }
    ahead.removeAll { $0 == job }
    failedUntil[job] = succeeded ? nil : now + config.retryAfterFailure
  }

  /// The jobs to start now, in priority order, within the limits.
  private mutating func startable(now: Instant) -> [Command] {
    guard !moving else { return [] }
    failedUntil = failedUntil.filter { $0.value > now }
    var commands: [Command] = []
    var authors: [PublicKey] = []
    for job in tapped + visible + ahead where canStart(job) {
      if case .profile(let author) = job {
        authors.append(author)
        running.insert(job)
        continue
      }
      guard count(job.kind) < limit(job.kind) else { continue }
      running.insert(job)
      commands.append(.start(job))
    }
    tapped.removeAll { running.contains($0) }
    // Authors beyond the batches that fit wait for a batch to end.
    var batchesLeft = limit(.profile) - profileBatches.count
    var queued = authors[...]
    while !queued.isEmpty {
      let batch = Array(queued.prefix(config.profileBatch))
      queued = queued.dropFirst(batch.count)
      guard batchesLeft > 0 else {
        for author in batch { running.remove(.profile(author)) }
        continue
      }
      batchesLeft -= 1
      profileBatches.append(batch)
      commands.append(.lookUpProfiles(batch))
    }
    return commands
  }

  /// Whether a started picture job may download what the cache does not hold: not in mobile data mode before the user
  /// tapped its box (R7). Read when the job starts.
  public func mayDownload(_ job: ResolveJob) -> Bool {
    !mobileData || allowed.contains(job)
  }

  private func canStart(_ job: ResolveJob) -> Bool {
    guard !running.contains(job), failedUntil[job] == nil, !refused.contains(job) else { return false }
    return !(mobileData && job.waitsForTapOnMobileData && !allowed.contains(job))
  }

  private func count(_ kind: ResolveJob.Kind) -> Int {
    kind == .profile ? profileBatches.count : running.lazy.filter { $0.kind == kind }.count
  }

  private func limit(_ kind: ResolveJob.Kind) -> Int { config.limits[kind] ?? 1 }

  private static func unique(_ jobs: [ResolveJob]) -> [ResolveJob] {
    var seen = Set<ResolveJob>()
    return jobs.filter { seen.insert($0).inserted }
  }
}
