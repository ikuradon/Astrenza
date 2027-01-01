import AstrenzaCore
import Foundation
import HTTPFetch
import NostrKit
import ResolverCore
import Sync
import SyncCore

/// What the resolvers keep across home timelines of the app's run (decision 0002, "Resolvers"), in memory only: NIP-05
/// verdicts with their expiry (`NIP05Verdicts`), and read link pages for `previewFor`, at most `previewCapacity`.
public actor ResolverMemory {
  public static let previewFor: Interval = .hours(1)
  public static let previewCapacity = 500

  private var verdicts = NIP05Verdicts()
  private var previews: [String: (preview: LinkPreview?, until: Instant)] = [:]

  public init() {}

  func verdict(_ key: NIP05Verdicts.Key, now: Instant) -> NIP05Verdict? { verdicts.verdict(key, now: now) }

  func record(_ verdict: NIP05Verdict, for key: NIP05Verdicts.Key, now: Instant) {
    verdicts.record(verdict, for: key, now: now)
  }

  func preview(_ url: String, now: Instant) -> LinkPreview?? {
    guard let entry = previews[url], now < entry.until else { return nil }
    return .some(entry.preview)
  }

  func record(_ preview: LinkPreview?, for url: String, now: Instant) {
    previews[url] = (preview, now + Self.previewFor)
    guard previews.count > Self.previewCapacity else { return }
    previews = previews.filter { now < $0.value.until }
    while previews.count > Self.previewCapacity {
      guard let first = previews.min(by: { ($0.value.until, $0.key) < ($1.value.until, $1.key) }) else { break }
      previews[first.key] = nil
    }
  }
}

/// The resolver shell of one home timeline (decision 0002, "Resolvers"; R1): it feeds `ResolveScheduler` the rows'
/// needs, the list's motion and mobile data mode, runs the jobs the scheduler starts, and sends what they bring to the
/// timeline (`results()`), which applies it once per display frame. Profiles and quoted or reposted notes are looked up
/// through the sync and reach the timeline from the store (a note lookup's end without a note is a result); everything
/// else is cached here (`ImageCache`, `ResolverMemory`).
public actor Resolvers {
  public struct Environment: Sendable {
    /// The kind 0 lookup of the account's sync (`Sync.lookUpProfiles`).
    public var lookUpProfiles: @Sendable ([PublicKey]) async -> ProfileLookupResult
    /// The by-id lookup of the account's sync (`Sync.lookUpNotes`): the notes, their hints, and whether a tap allowed
    /// the full plan.
    public var lookUpNotes: @Sendable ([PostName], [PostName: NoteHints], Bool) async -> NoteLookupResult
    public var nip05: any NIP05Resolving
    public var images: ImageCache
    public var previews: LinkPreviewLoader
    public var memory: ResolverMemory
    /// The monotonic clock (expiries, retries).
    public var now: @Sendable () -> Instant
    /// How the pictures and link previews of the account whose list this is come here; nil: from their own sites. Never
    /// another account's: the list keeps it for its life.
    public var pictures: PictureRoute?

    public init(
      lookUpProfiles: @escaping @Sendable ([PublicKey]) async -> ProfileLookupResult,
      lookUpNotes: @escaping @Sendable ([PostName], [PostName: NoteHints], Bool) async -> NoteLookupResult,
      nip05: any NIP05Resolving, images: ImageCache, previews: LinkPreviewLoader, memory: ResolverMemory,
      now: @escaping @Sendable () -> Instant, pictures: PictureRoute? = nil
    ) {
      self.lookUpProfiles = lookUpProfiles
      self.lookUpNotes = lookUpNotes
      self.nip05 = nip05
      self.images = images
      self.previews = previews
      self.memory = memory
      self.now = now
      self.pictures = pictures
    }
  }

  private let environment: Environment
  public private(set) var scheduler: ResolveScheduler
  private var continuation: AsyncStream<[ResolveResult]>.Continuation?
  private var stopped = false
  private var tasks: [Int: Task<Void, Never>] = [:]
  private var nextTask = 0
  /// The task of each picture on its way.
  private var pictures: [ResolveJob: Int] = [:]
  /// Where the notes of the last window's cards may be found (`send(_:noteHints:)`), for the lookups it starts.
  private(set) var noteHints: [PostName: NoteHints] = [:]

  public init(environment: Environment, config: ResolveScheduler.Config = ResolveScheduler.Config()) {
    self.environment = environment
    scheduler = ResolveScheduler(config: config)
  }

  /// What the jobs bring, as they bring it. One reader: a new call ends the stream before it.
  public func results() -> AsyncStream<[ResolveResult]> {
    continuation?.finish()
    let (stream, continuation) = AsyncStream.makeStream(of: [ResolveResult].self)
    self.continuation = continuation
    if stopped { continuation.finish() }
    return stream
  }

  public func send(_ input: ResolveScheduler.Input) {
    guard !stopped else { return }
    run(scheduler.handle(input, now: environment.now()))
  }

  /// A window with the hints of its cards' notes (merged across the rows that reference each, in the window's order):
  /// they replace the hints before, and the lookups the window starts take them. The jobs are keyed by id only, so
  /// two rows quoting one note share its lookup.
  /// `unknownPictures`: those of the window's rows whose size or blurhash nobody said yet. The account's preview server
  /// is asked about them; nobody else ever is.
  public func send(
    _ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints], unknownPictures: [String] = []
  ) {
    guard !stopped else { return }
    self.noteHints = noteHints
    if case .window(let visible, let ahead) = input, !unknownPictures.isEmpty, environment.pictures?.asksServer == true
    {
      send(.window(visible: visible, ahead: ahead + unknownPictures.map(ResolveJob.facts)))
    } else {
      send(input)
    }
  }

  /// Returns once every job started so far, and every job their ends started, has ended (tests wait on it instead of
  /// on time).
  func jobsEnded() async {
    while let task = tasks.values.first { await task.value }
  }

  /// Ends every job and the results; nothing starts after it.
  public func stop() {
    stopped = true
    for task in tasks.values { task.cancel() }
    tasks = [:]
    continuation?.finish()
  }

  /// Every command runs in a task of its own, also a picture that may not download and ends at once: its end then
  /// reaches the scheduler after `run` returned, so many of them never nest one `send` in another.
  private func run(_ commands: [ResolveScheduler.Command]) {
    for command in commands {
      if stops(command) { continue }
      nextTask += 1
      let number = nextTask
      let environment = environment
      var (mayDownload, tapped) = (true, false)
      if case .start(let job) = command {
        (mayDownload, tapped) = (scheduler.mayDownload(job), scheduler.allowed.contains(job))
        if job.kind == .image { pictures[job] = number }
      }
      let hints = hints(for: command)
      tasks[number] = Task { [mayDownload, tapped] in
        switch command {
        case .start(let job):
          let (ending, results) = await Self.perform(job, environment, mayDownload: mayDownload, tapped: tapped)
          self.ended(number, results, ending.input(job))
        case .lookUpProfiles(let authors):
          let result = await environment.lookUpProfiles(authors)
          // One stored before that nobody answered about is as old as it was.
          let found = result.found.intersection(result.answered)
          self.ended(
            number, result.answered.isEmpty ? [] : [.profilesAsked(result.answered)],
            .profilesFinished(authors, found: found))
        case .lookUpNotes(let ids, let tapped):
          let result = await environment.lookUpNotes(ids, hints, tapped)
          self.ended(number, Self.results(of: result), .notesFinished(ids, found: result.found))
        case .lookUpFacts(let pictures):
          let facts = await Self.facts(of: pictures, environment)
          let found = Set(facts.filter { $0.value.blurhash != nil }.keys)
          self.ended(number, facts.isEmpty ? [] : [.facts(facts)], .factsFinished(pictures, found: found))
        case .stop: break
        }
      }
    }
  }

  /// The hints of the notes `command` looks up.
  private func hints(for command: ResolveScheduler.Command) -> [PostName: NoteHints] {
    guard case .lookUpNotes(let ids, _) = command else { return [:] }
    let wanted = Set(ids)
    return noteHints.filter { wanted.contains($0.key) }
  }

  /// Whether `command` ends a picture's job, and ends it.
  private func stops(_ command: ResolveScheduler.Command) -> Bool {
    guard case .stop(let job) = command else { return false }
    pictures.removeValue(forKey: job).flatMap { tasks.removeValue(forKey: $0) }?.cancel()
    return true
  }

  /// A lookup's notes without a note, for the cards that wait for them; a found note reaches them from the store.
  static func results(of lookup: NoteLookupResult) -> [ResolveResult] {
    let failed = lookup.failed.subtracting(lookup.found).subtracting(lookup.notFound)
    let notFound = lookup.notFound.subtracting(lookup.found)
    return notFound.isEmpty && failed.isEmpty ? [] : [.notes(notFound: notFound, failed: failed)]
  }

  private func ended(_ task: Int, _ results: [ResolveResult], _ input: ResolveScheduler.Input) {
    let isWanted = tasks.removeValue(forKey: task) != nil
    guard !stopped else { return }
    if !results.isEmpty { continuation?.yield(results) }
    // The scheduler gave the place of a stopped one away, and may have started it anew.
    guard isWanted else { return }
    if let picture = pictures.first(where: { $0.value == task })?.key { pictures[picture] = nil }
    // Before the scheduler hears of the end, which ends what the tap allowed.
    let pictures = Self.picturesOfTappedPreviews(results, allowed: scheduler.allowed)
    send(input)
    for picture in pictures { send(.tapped(picture)) }
  }

  /// The pictures of read previews whose card the user tapped: the tap asked for the card with its picture, which in
  /// mobile data mode downloads only after a tap too and has no button of its own.
  static func picturesOfTappedPreviews(_ results: [ResolveResult], allowed: Set<ResolveJob>) -> [ResolveJob] {
    results.compactMap { result in
      guard case .preview(let url, let preview) = result, allowed.contains(.preview(url)),
        let image = preview?.image
      else { return nil }
      return .image(image, .preview)
    }
  }

  /// Runs one job: how it ended, and what it brought. `mayDownload` false: a picture comes from the cache only, and a
  /// miss ends `notCached`, which the scheduler judges when it arrives (mobile data mode before a tap, R7). `tapped`:
  /// the user asked for this one.
  static func perform(
    _ job: ResolveJob, _ environment: Environment, mayDownload: Bool = true, tapped: Bool = false
  ) async -> (ResolveJobEnding, [ResolveResult]) {
    switch job {
    case .profile, .freshProfile, .note, .facts:
      // These go out in batches (`lookUpProfiles`, `lookUpNotes`, `lookUpFacts`), never one by one.
      return (.failed, [])
    case .nip05(let author, let address):
      let key = NIP05Verdicts.Key(author: author, address: address)
      if let known = await environment.memory.verdict(key, now: environment.now()) {
        return (.succeeded, [.nip05(author, address, known)])
      }
      let result: Result<NIP05Resolution, NIP05LookupError>
      do {
        result = .success(try await environment.nip05.resolve(address))
      } catch {
        result = .failure(error)
      }
      guard let verdict = NIP05Check.verdict(for: author, result) else { return (NIP05Check.ending(result), []) }
      await environment.memory.record(verdict, for: key, now: environment.now())
      return (.succeeded, [.nip05(author, address, verdict)])
    case .image(let url, let use):
      return await image(url, use, environment, mayDownload: mayDownload, tapped: tapped)
    case .preview(let url):
      return await preview(url, environment, tapped: tapped)
    }
  }

  private static func image(
    _ url: String, _ use: ImageUse, _ environment: Environment, mayDownload: Bool, tapped: Bool
  ) async -> (ResolveJobEnding, [ResolveResult]) {
    let outcome = await environment.images.loadOutcome(
      url, use, by: environment.pictures, mayDownload: mayDownload, tapped: tapped)
    return switch outcome {
    case .ready: (.succeeded, pictureSize(url, use, environment) + [.image(url, use)])
    case .failed: (.failed, [])
    case .refused: (.refused, [])
    // The route holds pictures back and this list has not heard of it yet: a miss would start again at once.
    case .notCached: (mayDownload ? .failed : .notCached, [])
    }
  }

  /// What the preview server knows of pictures that are not on the device. One that is there shows at once, and nobody is
  /// asked about it.
  private static func facts(of pictures: [String], _ environment: Environment) async -> [String: PictureFacts] {
    var missing: [String] = []
    for picture in pictures where await !environment.images.isOnDevice(picture) { missing.append(picture) }
    return await environment.pictures?.facts(of: missing) ?? [:]
  }

  /// A link preview's or a post's media picture also brings its size: the card, or a single picture's box without
  /// `imeta dim`, shows it at its own aspect (a grid's cells keep theirs, and the link memory keeps every size). The
  /// size is the source picture's, orientation applied, never the thumbnail's: thumbnails of other sizes round to other
  /// aspects, and the same bytes must always give the same box. None when the thumbnail left memory already: it comes
  /// with the next load. Avatars and emoji are drawn in boxes of their own. A copy from the preview server brings its
  /// blurhash too.
  private static func pictureSize(_ url: String, _ use: ImageUse, _ environment: Environment) -> [ResolveResult] {
    guard use != .avatar, use != .emoji, let image = environment.images.image(url, use),
      let size = PictureSize(scaling: image.sourceWidth, image.sourceHeight)
    else { return [] }
    guard let blurhash = image.blurhash.flatMap(Blurhash.init) else { return [.pictureSize(url, size)] }
    return [.facts([url: PictureFacts(size: size, blurhash: blurhash)])]
  }

  /// A link page's preview: from memory while it holds, else read.
  private static func preview(
    _ url: String, _ environment: Environment, tapped: Bool
  ) async -> (ResolveJobEnding, [ResolveResult]) {
    if let known = await environment.memory.preview(url, now: environment.now()) {
      return (.succeeded, [.preview(url, known)])
    }
    switch await environment.previews.preview(url, by: environment.pictures, tapped: tapped) {
    case .read(let preview):
      await environment.memory.record(preview, for: url, now: environment.now())
      return (.succeeded, [.preview(url, preview)])
    case .failed:
      return (.failed, [])
    }
  }
}

/// How a job ended.
enum ResolveJobEnding: Sendable {
  case succeeded
  case failed
  /// The same answer again while nothing changes (`ResolveScheduler.Input.refused`).
  case refused
  /// A picture that might not download was not in the cache (`ResolveScheduler.Input.cacheMiss`).
  case notCached

  func input(_ job: ResolveJob) -> ResolveScheduler.Input {
    switch self {
    case .succeeded: .finished(job, succeeded: true)
    case .failed: .finished(job, succeeded: false)
    case .refused: .refused(job)
    case .notCached: .cacheMiss(job)
    }
  }
}
