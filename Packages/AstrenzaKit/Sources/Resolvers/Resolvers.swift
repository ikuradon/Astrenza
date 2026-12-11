import AstrenzaCore
import Foundation
import HTTPFetch
import NostrKit
import ResolverCore
import Sync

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
/// timeline (`results()`), which applies it once per display frame. Profiles are looked up through the sync and reach
/// the timeline from the store; everything else is cached here (`ImageCache`, `ResolverMemory`).
public actor Resolvers {
  public struct Environment: Sendable {
    /// The kind 0 lookup of the account's sync (`Sync.lookUpProfiles`): the authors it found.
    public var lookUpProfiles: @Sendable ([PublicKey]) async -> Set<PublicKey>
    public var nip05: any NIP05Resolving
    public var images: ImageCache
    public var previews: LinkPreviewLoader
    public var memory: ResolverMemory
    /// The monotonic clock (expiries, retries).
    public var now: @Sendable () -> Instant

    public init(
      lookUpProfiles: @escaping @Sendable ([PublicKey]) async -> Set<PublicKey>, nip05: any NIP05Resolving,
      images: ImageCache, previews: LinkPreviewLoader, memory: ResolverMemory, now: @escaping @Sendable () -> Instant
    ) {
      self.lookUpProfiles = lookUpProfiles
      self.nip05 = nip05
      self.images = images
      self.previews = previews
      self.memory = memory
      self.now = now
    }
  }

  /// The bytes of avatars and custom emoji one timeline downloads in mobile data mode (R7), by default. They load there
  /// without a tap, so a scroll past rows that each name a megabyte of them would spend data for as long as the user
  /// scrolls. Past it they are refused until the mode changes; what memory or the disk holds still shows.
  public static let mobileDataPictureBudget = 16 << 20

  private let environment: Environment
  public private(set) var scheduler: ResolveScheduler
  private let pictureBudget: Int
  /// The bytes of avatars and emoji downloaded so far by jobs started in mobile data mode.
  public private(set) var mobileDataDownloaded = 0
  /// The tasks whose download counts toward `mobileDataDownloaded`.
  private var spendingTasks: Set<Int> = []
  private var continuation: AsyncStream<[ResolveResult]>.Continuation?
  private var stopped = false
  private var tasks: [Int: Task<Void, Never>] = [:]
  private var nextTask = 0

  public init(
    environment: Environment, config: ResolveScheduler.Config = ResolveScheduler.Config(),
    mobileDataPictureBudget: Int = Resolvers.mobileDataPictureBudget
  ) {
    self.environment = environment
    scheduler = ResolveScheduler(config: config)
    pictureBudget = mobileDataPictureBudget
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

  private func run(_ commands: [ResolveScheduler.Command]) {
    var refused: [ResolveJob] = []
    for command in commands {
      let spends = scheduler.mobileData && Self.spendsPictureBudget(command)
      if spends, mobileDataDownloaded >= pictureBudget, case .start(let job) = command {
        refused.append(job)
        continue
      }
      nextTask += 1
      let number = nextTask
      let environment = environment
      if spends { spendingTasks.insert(number) }
      tasks[number] = Task {
        switch command {
        case .start(let job):
          let (ending, results) = await Self.perform(job, environment)
          self.ended(number, results, ending.input(job), downloaded: ending.downloaded)
        case .lookUpProfiles(let authors):
          let found = await environment.lookUpProfiles(authors)
          self.ended(number, [], .profilesFinished(authors, found: found))
        }
      }
    }
    for job in refused { send(.refused(job)) }
  }

  /// An avatar or an emoji: they load in mobile data mode without a tap.
  private static func spendsPictureBudget(_ command: ResolveScheduler.Command) -> Bool {
    switch command {
    case .start(.image(_, .avatar)), .start(.image(_, .emoji)): true
    default: false
    }
  }

  private func ended(
    _ task: Int, _ results: [ResolveResult], _ input: ResolveScheduler.Input, downloaded: Int = 0
  ) {
    tasks[task] = nil
    guard !stopped else { return }
    if spendingTasks.remove(task) != nil { mobileDataDownloaded += downloaded }
    if !results.isEmpty { continuation?.yield(results) }
    send(input)
    for image in Self.picturesOfTappedPreviews(results, allowed: scheduler.allowed) { send(.tapped(image)) }
  }

  /// The pictures of read previews whose card the user tapped: the tap asked for the card with its picture, which waits
  /// for a tap in mobile data mode too and has no button of its own.
  static func picturesOfTappedPreviews(_ results: [ResolveResult], allowed: Set<ResolveJob>) -> [ResolveJob] {
    results.compactMap { result in
      guard case .preview(let url, let preview) = result, allowed.contains(.preview(url)),
        let image = preview?.image
      else { return nil }
      return .image(image, .preview)
    }
  }

  /// Runs one job: how it ended, and what it brought.
  static func perform(_ job: ResolveJob, _ environment: Environment) async -> (ResolveJobEnding, [ResolveResult]) {
    switch job {
    case .profile:
      // Profiles go out in batches (`lookUpProfiles`), never one by one.
      return (.failed, [])
    case .nip05(let author, let address):
      let key = NIP05Verdicts.Key(author: author, address: address)
      if let known = await environment.memory.verdict(key, now: environment.now()) {
        return (.succeeded(downloaded: 0), [.nip05(author, address, known)])
      }
      let result: Result<NIP05Resolution, NIP05LookupError>
      do {
        result = .success(try await environment.nip05.resolve(address))
      } catch {
        result = .failure(error)
      }
      guard let verdict = NIP05Check.verdict(for: author, result) else { return (.failed, []) }
      await environment.memory.record(verdict, for: key, now: environment.now())
      return (.succeeded(downloaded: 0), [.nip05(author, address, verdict)])
    case .image(let url, let use):
      switch await environment.images.loadOutcome(url, use) {
      case .ready(let downloaded): return (.succeeded(downloaded: downloaded), [.image(url, use)])
      case .failed: return (.failed, [])
      case .refused: return (.refused, [])
      }
    case .preview(let url):
      return await preview(url, environment)
    }
  }

  /// A link page's preview: from memory while it holds, else read.
  private static func preview(_ url: String, _ environment: Environment) async -> (ResolveJobEnding, [ResolveResult]) {
    if let known = await environment.memory.preview(url, now: environment.now()) {
      return (.succeeded(downloaded: 0), [.preview(url, known)])
    }
    switch await environment.previews.preview(url) {
    case .read(let preview):
      await environment.memory.record(preview, for: url, now: environment.now())
      return (.succeeded(downloaded: 0), [.preview(url, preview)])
    case .failed:
      return (.failed, [])
    }
  }
}

/// How a job ended.
enum ResolveJobEnding: Sendable {
  /// `downloaded`: the bytes of a picture it took from the network.
  case succeeded(downloaded: Int)
  case failed
  /// The same answer again while nothing changes (`ResolveScheduler.Input.refused`).
  case refused

  func input(_ job: ResolveJob) -> ResolveScheduler.Input {
    switch self {
    case .succeeded: .finished(job, succeeded: true)
    case .failed: .finished(job, succeeded: false)
    case .refused: .refused(job)
    }
  }

  var downloaded: Int {
    if case .succeeded(let downloaded) = self { downloaded } else { 0 }
  }
}
