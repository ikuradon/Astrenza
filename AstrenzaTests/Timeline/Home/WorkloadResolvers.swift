import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers

@testable import Astrenza

/// The resolvers of the home workload: the real `ResolveScheduler` decides what starts and when, as in the app's
/// `Resolvers`; each started job ends after a seeded number of frames with a synthetic result, and some fail. A profile
/// lookup stores a kind 0 in the world's store (pictures, a NIP-05 address, a custom emoji in the name), which reaches
/// the source through the store like every other event; a picture is kept in the workload's cache before its result
/// is announced, as `ImageCache.load` does; verdicts and link previews are results. In mobile data mode an avatar or an
/// emoji that may not download (`ResolveScheduler.mayDownload`) and is not in the cache ends as a cache miss, which the
/// scheduler judges as it does the app's cache-only load (R7). Nothing here touches the network.
@MainActor
final class WorkloadResolvers: HomeResolverFeed {
  struct Tally: CustomStringConvertible {
    var started = 0
    var profiles = 0
    var verdicts = 0
    var pictures = 0
    var previews = 0
    var failed = 0
    /// Jobs started in mobile data mode after a tap on their box, and the jobs that waited for one.
    var tapped = 0
    /// Pictures the cache did not hold in mobile data mode before a tap: nothing downloaded.
    var missed = 0
    /// Taps on each kind of load button in mobile data mode.
    var buttonTaps: [LoadButton: Int] = [:]
    /// Tapped pictures whose result came back, by use.
    var tappedLoaded: [ImageUse: Int] = [:]
    /// Starts while the list moved (a drag or a momentum that was already going in the frame before).
    var startedWhileMoving = 0

    var description: String {
      "resolver jobs \(started) (profiles \(profiles), verdicts \(verdicts), pictures \(pictures), "
        + "previews \(previews), failed \(failed), tapped \(tapped), missed \(missed), "
        + "taps box \(buttonTaps[.box, default: 0]) avatar \(buttonTaps[.avatar, default: 0]) "
        + "text \(buttonTaps[.text, default: 0]), tapped loaded avatar \(tappedLoaded[.avatar, default: 0]) "
        + "emoji \(tappedLoaded[.emoji, default: 0]))"
    }
  }

  /// The load buttons of a row in mobile data mode (R7).
  enum LoadButton: CaseIterable, CustomStringConvertible {
    /// A media box's or a link card's.
    case box
    /// The avatar's: the avatar and the name's emoji.
    case avatar
    /// The avatar's on a row whose text draws emoji not loaded: the text's emoji with the avatar's pictures.
    case text

    var description: String {
      switch self {
      case .box: "box"
      case .avatar: "avatar"
      case .text: "text"
      }
    }
  }

  private(set) var scheduler = ResolveScheduler()
  /// Jobs a tap asked for.
  private var tappedJobs: Set<ResolveJob> = []
  private(set) var tally = Tally()
  /// The pictures the rows draw (set on `ResolverDisplay.shared` while the workload runs).
  let images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
  /// Whether the list moves now and moved at the end of the frame before (set by the simulation each frame).
  var listMoves = false
  private var random: SeededRandom
  private var now: Int64 = 0
  /// Started commands, each with the time it ends, in start order.
  private var running: [Running] = []
  /// The run's first picture job failed, and its first NIP-05 check brought a verdict (`finish`).
  private var forcedFailure = false
  private var forcedVerdict = false

  private struct Running {
    let at: Int64
    let command: ResolveScheduler.Command
    /// What `ResolveScheduler.mayDownload` said when the job started.
    let mayDownload: Bool
  }

  init(seed: UInt64) {
    random = SeededRandom(seed: seed).fork(0x7E_501E)
  }

  func send(_ input: ResolveScheduler.Input) {
    if case .tapped(let job) = input {
      tally.tapped += 1
      tappedJobs.insert(job)
    }
    run(scheduler.handle(input, now: Instant(milliseconds: now)))
  }

  /// Ends the jobs due by `milliseconds`: stores looked-up profiles (`store`: in the world's store, or the profile
  /// workload's), and returns the results for the source.
  func answer(until milliseconds: Int64, store: (Event) -> Void) -> [ResolveResult] {
    now = milliseconds
    var results: [ResolveResult] = []
    // The earliest due first; `firstIndex` keeps commands due at the same time in start order.
    while let earliest = running.map(\.at).min(), earliest <= milliseconds,
      let next = running.firstIndex(where: { $0.at == earliest })
    {
      let ended = running.remove(at: next)
      switch ended.command {
      case .lookUpProfiles(let authors):
        let found = lookUp(authors, store: store)
        send(.profilesFinished(authors, found: found))
      case .lookUpNotes(let ids, _):
        // No relay of the world holds a note asked by id.
        results.append(.notes(notFound: Set(ids), failed: []))
        send(.notesFinished(ids, found: []))
      case .start(let job) where !ended.mayDownload && !cached(job):
        tally.missed += 1
        send(.cacheMiss(job))
      case .start(let job):
        if let result = finish(job) {
          if case .image(_, let use) = job, tappedJobs.contains(job) { tally.tappedLoaded[use, default: 0] += 1 }
          results.append(result)
          send(.finished(job, succeeded: true))
        } else {
          tally.failed += 1
          send(.finished(job, succeeded: false))
        }
      }
    }
    return results
  }

  private func run(_ commands: [ResolveScheduler.Command]) {
    for command in commands {
      tally.started += 1
      if listMoves { tally.startedWhileMoving += 1 }
      let frames: ClosedRange<Int64>
      var mayDownload = true
      switch command {
      case .lookUpProfiles, .lookUpNotes: frames = 4...40
      case .start(let job):
        frames = 1...20
        mayDownload = scheduler.mayDownload(job)
      }
      running.append(
        Running(
          at: now + random.int64(in: frames) * HomeWorkloadSimulation.worldStep, command: command,
          mayDownload: mayDownload))
    }
  }

  /// Whether a picture job's picture is in the cache (a job other than a picture's needs no download).
  private func cached(_ job: ResolveJob) -> Bool {
    guard case .image(let url, let use) = job else { return true }
    return images.image(url, use) != nil
  }

  /// Whether a `kind` load button was tapped in this run.
  func tapped(_ kind: LoadButton) -> Bool { tally.buttonTaps[kind, default: 0] > 0 }

  /// A tap on a `kind` load button (its jobs reach `send` as taps).
  func count(_ kind: LoadButton) { tally.buttonTaps[kind, default: 0] += 1 }

  /// One in ten authors has no profile on any relay.
  private func lookUp(_ authors: [PublicKey], store: (Event) -> Void) -> Set<PublicKey> {
    var found = Set<PublicKey>()
    var events: [Event] = []
    for author in authors where random.int64(in: 0...9) > 0 {
      guard let signer = Self.signer(of: author) else { continue }
      let label = Self.label(of: author)
      let content = """
        {"name":"resolved \(label) :wave:","picture":"https://avatars.example.com/\(label).png",\
        "banner":"https://avatars.example.com/\(label)-banner.png","nip05":"author\(label)@example.com"}
        """
      events.append(
        signer.sign(
          createdAt: World.epoch + now / 1000, kind: 0, tags: [["emoji", "wave", Self.wave]], content: content))
      found.insert(author)
    }
    for event in events { store(event) }
    tally.profiles += found.count
    return found
  }

  /// A job's result, or `nil` when it failed: one in eight, the run's first picture always, its first NIP-05 check
  /// never. The rows on screen, and so the jobs, follow the OS's text layout; a run that left these two to chance
  /// could miss a failure or a verdict on another OS.
  private func finish(_ job: ResolveJob) -> ResolveResult? {
    var fails = random.int64(in: 0...7) == 0
    switch job {
    case .image where !forcedFailure:
      forcedFailure = true
      fails = true
    case .nip05 where !forcedVerdict:
      forcedVerdict = true
      fails = false
    default:
      break
    }
    guard !fails else { return nil }
    switch job {
    case .profile, .note:
      return nil
    case .nip05(let author, let address):
      tally.verdicts += 1
      return .nip05(author, address, random.int64(in: 0...3) == 0 ? .notVerified : .verified)
    case .image(let url, let use):
      images.keep(Self.pictures[Int(Self.hash(url) % UInt64(Self.pictures.count))], for: url, use)
      tally.pictures += 1
      return .image(url, use)
    case .preview(let url):
      tally.previews += 1
      let label = Self.hash(url) % 1000
      let preview =
        random.int64(in: 0...4) == 0
        ? nil
        : LinkPreview(
          title: String(repeating: "A long synthetic page title \(label) ", count: Int(random.int64(in: 1...8))),
          image: random.int64(in: 0...1) == 0 ? nil : "https://example.com/og/\(label).png")
      return .preview(url, preview)
    }
  }

  static let wave = "https://emoji.example.com/wave.png"

  /// Tall, wide, tiny and ordinary pictures: none may change a box's size.
  static let pictures: [DecodedImage] = [(10, 3000), (3000, 10), (1, 1), (800, 600), (64, 64)].map {
    HomeResolverLayoutTests.picture(width: $0.0, height: $0.1)
  }

  private static func signer(of author: PublicKey) -> TestSigner? {
    HomeWorld.signer(of: author) ?? (HomeWorldPlan.stranger.publicKey == author ? HomeWorldPlan.stranger : nil)
  }

  private static func label(of author: PublicKey) -> String {
    HomeWorldPlan.authors.firstIndex { $0.publicKey == author }.map(String.init) ?? "stranger"
  }

  /// A stable hash of a URL's bytes (FNV-1a; `Hasher` differs between runs).
  private static func hash(_ text: String) -> UInt64 {
    text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
  }
}
