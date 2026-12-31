import TimelineSources

// Debug builds on the simulator only (decision 0002, "Content-sized rows"): the real-data mode's growing link cards,
// media boxes, reposts and quote cards.
#if DEBUG
  import Foundation
  import HomeTimeline
  import NostrKit
  import ResolverCore

  /// The home replay's link pages and picture sizes: the source's resolver feed, answering in virtual time so the
  /// replayed rows grow (a declared, compensated height change, held during a fling) like the app's rows when their
  /// pages are read and their pictures load. Each job is answered once, after a delay of 0.3-3 s of virtual time picked
  /// by the URL. A page job: half of the pages name a picture with its size (a large card at that aspect, no picture to
  /// load), three in eight a title and a description (a compact card), the rest nothing (the plain card stays, as after
  /// a failed page). A media picture's job (`.media`, `.mediaCell`): its size only, never a picture (the replay has no
  /// cache), so a single picture without `imeta dim` takes its box at that aspect (the source keeps no other media's
  /// size). A note's job (`.note`) of a note only a lookup stores (`HomeReplayFeed.lookedUpIDs`): the note, which the
  /// harness stores and hands to the source as the app's lookup does, so a repost shown with its placeholder draws its
  /// target and a quote card shown small draws the note. Other notes are not answered. It takes the source's resolver
  /// windows only at rest, pictures included.
  ///
  /// Jobs start only at rest, so an answer due after 0.3-3 s rarely lands in a fling. The first page asked before the
  /// fling that grows its card, the first picture size that changes a shown box's height, the first note a repost
  /// shown with its placeholder waits for and the first a quote card shown small waits for are parked instead, and the fling's coast receives them (`coast()`), so every
  /// seed that asked one holds a growth until the momentum ends. After the fling (`stopParking(at:)`) nothing is
  /// parked, and an answer parked but not received is due like the others.
  @MainActor
  final class HomeReplayPreviews: HomeResolverFeed {
    /// What is due: results for the source, and notes for the harness to store.
    struct Answers {
      var results: [ResolveResult] = []
      var notes: [EventID] = []

      var isEmpty: Bool { results.isEmpty && notes.isEmpty }
    }

    /// Answers not given yet, with the virtual time each is due, in the order they were asked.
    private var waiting: [(answer: ResolveResult, due: Int64)] = []
    private var waitingNotes: [(id: EventID, due: Int64)] = []
    private var asked: Set<ResolveJob> = []
    /// The answers that wait for the fling's coast (a page's, a picture size's and a note per kind of card at most),
    /// and whether a job is still parked.
    private var parked: [ResolveResult] = []
    private var parkedNotes: [WaitingCard: EventID] = [:]
    private var parks = true
    /// The notes only a lookup stores (set by the harness from the trace).
    var lookedUp: Set<EventID> = []
    /// A row whose height storing a note changes: a repost shown with its placeholder, a quote shown with its small card.
    enum WaitingCard: CaseIterable {
      case repost
      case quote
    }

    /// The card of a row the list shows whose height storing note `id` changes, if any. Set by the harness for the list
    /// it shows.
    var growsCard: @MainActor (EventID) -> WaitingCard? = { _ in nil }
    /// Whether a picture size for `url` changes the height of a box the list shows: a single picture without `dim`
    /// (`HomePost.learningMediaURL`) not under a content warning. Set by the harness for the list it shows.
    var growsBox: @MainActor (String) -> Bool = { _ in false }
    /// The virtual time of the replay (set by the harness before it asks for due answers).
    var now: Int64 = 0
    private var listMoves = false
    /// Jobs answered.
    private(set) var answered = 0

    func send(_ input: ResolveScheduler.Input) {
      if case .moving(let moves) = input { listMoves = moves }
      guard !listMoves, case .window(let visible, let ahead) = input else { return }
      for job in visible + ahead {
        if case .note(.id(let id)) = job {
          guard lookedUp.contains(id), asked.insert(job).inserted else { continue }
          if parks, let card = growsCard(id), parkedNotes[card] == nil {
            parkedNotes[card] = id
          } else {
            waitingNotes.append((id, now + 300 + Int64(Self.hash(id.hex) % 2_700)))
          }
          continue
        }
        guard let answer = Self.answer(job), asked.insert(job).inserted else { continue }
        if parks, grows(answer), !parked.contains(where: { $0.isPage == answer.isPage }) {
          parked.append(answer)
        } else {
          waiting.append((answer, now + 300 + Int64(Self.hash(answer.replayURL) % 2_700)))
        }
      }
    }

    /// In the fling's coast: the parked answers, once.
    func coast() -> Answers {
      guard !parked.isEmpty || !parkedNotes.isEmpty else { return Answers() }
      defer { (parked, parkedNotes) = ([], [:]) }
      parks = false
      let answers = Answers(results: parked, notes: WaitingCard.allCases.compactMap { parkedNotes[$0] })
      answered += answers.results.count + answers.notes.count
      return answers
    }

    /// The fling is over: nothing more is parked, and an answer still parked is due from `time` like any other.
    func stopParking(at time: Int64) {
      parks = false
      waiting += parked.map { (answer: $0, due: time + 300) }
      waitingNotes += WaitingCard.allCases.compactMap { parkedNotes[$0] }.map { (id: $0, due: time + 300) }
      (parked, parkedNotes) = ([], [:])
    }

    func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) {
      send(input)
    }

    /// The answers due by `time`, in the order they were asked.
    func due(by time: Int64) -> Answers {
      now = max(now, time)
      let due = Answers(
        results: waiting.filter { $0.due <= time }.map(\.answer),
        notes: waitingNotes.filter { $0.due <= time }.map(\.id))
      waiting.removeAll { $0.due <= time }
      waitingNotes.removeAll { $0.due <= time }
      answered += due.results.count + due.notes.count
      return due
    }

    /// Whether `answer` grows a row: a page that names something, or a size that changes a shown box's height (a box
    /// wider than the cap's aspect is lower; a narrower one keeps the cap height).
    private func grows(_ answer: ResolveResult) -> Bool {
      switch answer {
      case .preview(_, let preview): preview != nil
      case .pictureSize(let url, let size):
        HomeMediaLayout.aspect(of: size) > HomeMediaLayout.capAspect && growsBox(url)
      default: false
      }
    }

    /// What the replay answers to `job`: a page job its page, a media picture's job its size; `nil` for the others.
    static func answer(_ job: ResolveJob) -> ResolveResult? {
      switch job {
      case .preview(let url): .preview(url, preview(of: url))
      case .image(let url, .media), .image(let url, .mediaCell): pictureSize(of: url).map { .pictureSize(url, $0) }
      default: nil
      }
    }

    /// The size of the picture at `url`, by its hash: three in four landscape (a box lower than the cap), the rest
    /// portrait (a narrower box at the cap height), some taller than the tallest box.
    static func pictureSize(of url: String) -> PictureSize? {
      let hash = Self.hash(url)
      let height = hash % 4 == 0 ? 1_300 + Int(hash / 4 % 1_500) : 450 + Int(hash / 4 % 550)
      return PictureSize(width: 1_200, height: height)
    }

    /// The page at `url`: a large card's, a compact card's, or none, by its hash.
    static func preview(of url: String) -> LinkPreview? {
      let hash = Self.hash(url)
      let label = hash % 1000
      switch hash % 8 {
      case 0..<4:
        return LinkPreview(
          title: "A replayed page \(label)", image: "https://example.com/og/\(label).png",
          imageSize: PictureSize(width: 1200, height: Int(450 + hash / 3 % 700)))
      case 4..<7:
        return LinkPreview(
          title: String(repeating: "A replayed page with a long title \(label) ", count: Int(1 + hash / 3 % 3)),
          description: String(repeating: "What the page says, at some length \(label). ", count: Int(1 + hash / 9 % 3)),
          image: nil)
      default:
        return nil
      }
    }

    /// A stable hash of a URL's bytes (FNV-1a; `Hasher` differs between runs).
    static func hash(_ text: String) -> UInt64 {
      text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
  }

  extension ResolveResult {
    /// The URL a replay's answer is for (a page's or a picture's).
    fileprivate var replayURL: String {
      switch self {
      case .preview(let url, _), .pictureSize(let url, _), .image(let url, _): url
      case .nip05, .notes, .facts, .profilesAsked: ""
      }
    }

    /// A page's answer, not a picture size.
    fileprivate var isPage: Bool {
      if case .preview = self { true } else { false }
    }
  }
#endif
