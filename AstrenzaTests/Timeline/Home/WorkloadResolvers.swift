import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SyncCore

@testable import Astrenza
@testable import TimelineSources

/// The resolvers of the home workload: the real `ResolveScheduler` decides what starts and when, as in the app's
/// `Resolvers`; each started job ends after a seeded number of frames with a synthetic result, and some fail. A profile
/// lookup stores a kind 0 in the world's store (pictures, a NIP-05 address, a custom emoji in the name), which reaches
/// the source through the store like every other event; a picture is kept in the workload's cache before its result
/// is announced, as `ImageCache.load` does; verdicts and link previews are results. In mobile data mode an avatar or an
/// emoji that may not download (`ResolveScheduler.mayDownload`) and is not in the cache ends as a cache miss, which the
/// scheduler judges as it does the app's cache-only load (R7). A note lookup finds what the store holds, and of the
/// notes only a lookup stores (`HomeWorldPlan.lookedUp`) stores some in the world's store, ends some not found and fails
/// some, seeded; any other note ends not found. Nothing here touches the network.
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
    /// Tapped pictures that loaded, by use: those started in mobile data mode, which only the tap let download.
    var tappedLoaded: [ImageUse: Int] = [:]
    /// Starts of what waits for rest while the list moved (in the frame before already).
    var startedWhileMoving = 0
    /// Note lookups (batches) started, and those started while the list moved.
    var noteLookups = 0
    var noteLookupsWhileMoving = 0
    /// How the looked-up notes ended: stored by the lookup, not found, failed.
    var notesStored = 0
    var notesNotFound = 0
    var notesFailed = 0

    var description: String {
      "resolver jobs \(started) (profiles \(profiles), verdicts \(verdicts), pictures \(pictures), "
        + "previews \(previews), failed \(failed), tapped \(tapped), missed \(missed), "
        + "taps box \(buttonTaps[.box, default: 0]) avatar \(buttonTaps[.avatar, default: 0]) "
        + "text \(buttonTaps[.text, default: 0]), tapped loaded avatar \(tappedLoaded[.avatar, default: 0]) "
        + "emoji \(tappedLoaded[.emoji, default: 0]), note lookups \(noteLookups) (stored \(notesStored), "
        + "not found \(notesNotFound), failed \(notesFailed)))"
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
  private var (forcedFailure, forcedVerdict) = (false, false)
  /// The slow jobs, the hold's exercise for content growth: while `parksGrowth`, the first job of each kind that ends
  /// whose result changes a row's layout (`growsRow`: a link page, a single picture without `imeta dim`;
  /// `lookupGrowsRow`: a note lookup that may store a repost's target) is parked instead until `releaseParked` lets it
  /// end in a momentum, where one would rarely land by itself: all end within a third of a second. One slot per kind: a
  /// page parked first must not keep every picture loading before a media box's growth can be held.
  var parksGrowth = false
  var growsRow: (ResolveJob) -> Bool = { if case .preview = $0 { true } else { false } }
  var lookupGrowsRow: ([PostName]) -> Bool = { _ in false }
  private var parked: [Running] = []
  /// Every page read names nothing (no link card grows: the growth left is the media's).
  var pagesNameNothing = false
  /// No media picture announces its size (no media box grows).
  var picturesNameNoSize = false
  /// Pictures that always load (an exercise's precondition); the seeded failure is still drawn, so the rest stays.
  var alwaysLoads: Set<String> = []
  /// The notes only a lookup stores, by id, and how many of them a lookup asked for so far.
  private let lookedUp: [EventID: Event]
  private var lookedUpAsked = 0
  /// The hints of the last window's cards.
  private(set) var noteHints: [PostName: NoteHints] = [:]

  private struct Running {
    let at: Int64
    let command: ResolveScheduler.Command
    /// What `ResolveScheduler.mayDownload` said when the job started.
    let mayDownload: Bool
    /// Mobile data mode was on when the job started.
    let mobileData: Bool
    /// A released page ends when it is due: it is never parked again.
    var parks = true
  }

  init(seed: UInt64, lookedUp: [Event] = []) {
    random = SeededRandom(seed: seed).fork(0x7E_501E)
    self.lookedUp = Dictionary(lookedUp.map { ($0.id, $0) }) { first, _ in first }
  }

  func send(_ input: ResolveScheduler.Input) {
    if case .tapped(let job) = input {
      tally.tapped += 1
      tappedJobs.insert(job)
    }
    run(scheduler.handle(input, now: Instant(milliseconds: now)))
  }

  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) {
    self.noteHints = noteHints
    send(input)
  }

  /// Ends the jobs due by `milliseconds`: stores looked-up profiles and notes (`store`: in the world's store, or the
  /// profile workload's; `stored` says whether it holds a note), and returns the results for the source.
  func answer(
    until milliseconds: Int64, store: (Event) -> Void, stored: (EventID) -> Bool = { _ in false }
  ) -> [ResolveResult] {
    now = milliseconds
    var results: [ResolveResult] = []
    // The earliest due first; `firstIndex` keeps commands due at the same time in start order.
    while let earliest = running.map(\.at).min(), earliest <= milliseconds,
      let next = running.firstIndex(where: { $0.at == earliest })
    {
      let ended = running.remove(at: next)
      switch ended.command {
      case .lookUpProfiles(let authors):
        send(.profilesFinished(authors, found: lookUp(authors, store: store)))
      case .lookUpNotes(let ids, _) where parksGrowth && ended.parks && !parksLookup && lookupGrowsRow(ids):
        parked.append(ended)
      case .lookUpNotes(let ids, _):
        let ended = lookUpNotes(ids, store: store, stored: stored)
        if !ended.notFound.isEmpty || !ended.failed.isEmpty {
          results.append(.notes(notFound: ended.notFound, failed: ended.failed))
        }
        send(.notesFinished(ids, found: ended.found))
      case .lookUpFacts, .stop: break  // Only a preview server is asked, and the workloads have none.
      case .start(let job) where !ended.mayDownload && !cached(job):
        tally.missed += 1
        send(.cacheMiss(job))
      case .start(let job) where parksGrowth && ended.parks && !parks(sameKindAs: job) && growsRow(job):
        parked.append(ended)
      case .start(let job):
        let tapLoad = ended.mobileData && tappedJobs.contains(job)
        if let result = finish(job, tapLoad: tapLoad) {
          results += pictureSize(of: result)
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
      let frames: ClosedRange<Int64>
      var mayDownload = true
      switch command {
      case .stop(let job):
        running.removeAll { $0.command == .start(job) }
        parked.removeAll { $0.command == .start(job) }
        continue
      case .lookUpProfiles, .lookUpFacts: frames = 4...40
      case .lookUpNotes:
        frames = 4...40
        tally.noteLookups += 1
        if listMoves { tally.noteLookupsWhileMoving += 1 }
      case .start(let job):
        frames = 1...20
        mayDownload = scheduler.mayDownload(job)
      }
      tally.started += 1
      if listMoves, command.waitsForRest { tally.startedWhileMoving += 1 }
      running.append(
        Running(
          at: now + random.int64(in: frames) * HomeWorkloadSimulation.worldStep, command: command,
          mayDownload: mayDownload, mobileData: scheduler.mobileData))
    }
  }

  /// Whether a picture job's picture is in the cache (a job other than a picture's needs no download).
  private func cached(_ job: ResolveJob) -> Bool {
    guard case .image(let url, let use) = job else { return true }
    return images.image(url, use) != nil
  }

  /// A note the store holds is found. Of the notes only a lookup stores, the run's first is stored, its second not
  /// found and its third failed (which notes show, and so which lookups run, follows the OS's text layout), the rest
  /// seeded: one in five not found, one in five failed. Every other note is on no relay of the world: not found.
  private func lookUpNotes(
    _ names: [PostName], store: (Event) -> Void, stored: (EventID) -> Bool
  ) -> NoteLookupResult {
    var ended = NoteLookupResult()
    for name in names {
      if name.id.map(stored) == true {
        ended.found.insert(name)
        continue
      }
      guard let note = name.id.flatMap({ lookedUp[$0] }) else {
        ended.notFound.insert(name)
        continue
      }
      lookedUpAsked += 1
      let roll = lookedUpAsked <= 3 ? [2, 1, 0][lookedUpAsked - 1] : random.int64(in: 0...4)
      switch roll {
      case 0:
        tally.notesFailed += 1
        ended.failed.insert(name)
      case 1:
        tally.notesNotFound += 1
        ended.notFound.insert(name)
      default:
        tally.notesStored += 1
        store(note)
        ended.found.insert(name)
      }
    }
    return ended
  }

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
  /// never, and the first avatar and the first emoji a tap loads in mobile data mode (`tapLoad`) never (the forced
  /// failure takes the next picture).
  /// The rows on screen, and so the jobs, follow the OS's text layout; a run that left these to chance could miss a
  /// failure, a verdict or a tapped picture that loads on another OS. With mobile data mode on from the launch, the
  /// first picture allowed to download is a tapped one, and which tapped picture ends first follows the rows shown.
  private func finish(_ job: ResolveJob, tapLoad: Bool) -> ResolveResult? {
    var fails = random.int64(in: 0...7) == 0
    switch job {
    case .image(_, let use) where tapLoad && isFirstTapped(use):
      fails = false
    case .image where !forcedFailure:
      forcedFailure = true
      fails = true
    case .nip05 where !forcedVerdict:
      forcedVerdict = true
      fails = false
    default:
      break
    }
    if case .image(let url, _) = job, alwaysLoads.contains(url) { fails = false }
    guard !fails else { return nil }
    switch job {
    case .profile, .freshProfile, .facts, .note:
      return nil
    case .nip05(let author, let address):
      tally.verdicts += 1
      return .nip05(author, address, random.int64(in: 0...3) == 0 ? .notVerified : .verified)
    case .image(let url, let use):
      images.keep(Self.picture(for: url), for: url, use)
      tally.pictures += 1
      tally.tappedLoaded[use, default: 0] += tapLoad ? 1 : 0
      return .image(url, use)
    case .preview(let url):
      tally.previews += 1
      return .preview(url, page(url))
    }
  }

  /// Whether a tap's load of a picture of `use` is the first of an avatar or an emoji.
  private func isFirstTapped(_ use: ImageUse) -> Bool {
    (use == .avatar || use == .emoji) && tally.tappedLoaded[use, default: 0] == 0
  }

  static let wave = "https://emoji.example.com/wave.png"

  /// Tall, wide, tiny and ordinary pictures: none may change a box's size but through its row's layout (a single
  /// picture without `imeta dim` takes its picture's aspect, a declared change).
  static let pictures: [DecodedImage] = [(10, 3000), (3000, 10), (1, 1), (800, 600), (64, 64)].map {
    HomeResolverLayoutTests.picture(width: $0.0, height: $0.1)
  }

  /// The picture a URL loads as, the same in every run.
  static func picture(for url: String) -> DecodedImage { pictures[Int(hash(url) % UInt64(pictures.count))] }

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

extension WorkloadResolvers {
  /// Lets the parked jobs end at the next answer: whether their rows are then held is the hold's to decide.
  func releaseParked() {
    for job in parked {
      running.append(
        Running(at: now, command: job.command, mayDownload: job.mayDownload, mobileData: job.mobileData, parks: false))
    }
    parked = []
  }

  /// Whether a job of `job`'s kind (a page, or a picture) is parked.
  fileprivate func parks(sameKindAs job: ResolveJob) -> Bool {
    parked.contains { running in
      guard case .start(let other) = running.command else { return false }
      return other.kind == job.kind
    }
  }

  /// Whether `post` is one of the notes only a lookup stores (`HomeWorldPlan.lookedUp`).
  func storesOnlyByLookup(_ post: HomePost) -> Bool { lookedUp[post.id] != nil }

  /// Whether a note lookup is parked.
  fileprivate var parksLookup: Bool {
    parked.contains { running in
      if case .lookUpNotes = running.command { return true }
      return false
    }
  }

  /// Whether a `kind` load button was tapped in this run.
  func tapped(_ kind: LoadButton) -> Bool { tally.buttonTaps[kind, default: 0] > 0 }

  /// A tap on a `kind` load button (its jobs reach `send` as taps).
  func count(_ kind: LoadButton) { tally.buttonTaps[kind, default: 0] += 1 }

  /// The page at `url`: nothing when the run's pages name nothing, else four in five a page with a title.
  fileprivate func page(_ url: String) -> LinkPreview? {
    guard !pagesNameNothing, random.int64(in: 0...4) != 0 else { return nil }
    let hash = Self.hash(url)
    let label = hash % 1000
    // The description and the stated size follow the URL, not the generator: the run's other draws stay as they were.
    let title = String(repeating: "A long synthetic page title \(label) ", count: Int(random.int64(in: 1...8)))
    let image = random.int64(in: 0...1) == 0 ? nil : "https://example.com/og/\(label).png"
    let description = String(repeating: "A synthetic description \(label) ", count: Int(1 + hash / 1000 % 6))
    return LinkPreview(
      title: title, description: hash % 3 == 0 ? nil : description, image: image,
      imageSize: hash % 2 == 0 ? PictureSize(width: 1200, height: Int(400 + hash / 50 % 800)) : nil)
  }

  /// A link preview's or a media picture brings its size, as the app's resolvers announce it from the decoded picture's source.
  fileprivate func pictureSize(of result: ResolveResult) -> [ResolveResult] {
    guard case .image(let url, let use) = result, use != .avatar, use != .emoji, !picturesNameNoSize || use != .media,
      let picture = images.image(url, use),
      let size = PictureSize(scaling: picture.sourceWidth, picture.sourceHeight)
    else { return [] }
    return [.pictureSize(url, size)]
  }
}
