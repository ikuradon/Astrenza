import TimelineSources

// Debug builds on the simulator only (decision 0002, "Content-sized rows"): the real-data mode's growing link cards.
#if DEBUG
  import Foundation
  import NostrKit
  import ResolverCore

  /// The home replay's link pages: the source's resolver feed, answering the link cards of the trace's notes in virtual
  /// time, so the replayed rows grow (a declared, compensated height change, held during a fling) like the app's rows
  /// when their pages are read. Only page jobs are answered, each once, after a delay of 0.3-3 s of virtual time picked
  /// by the URL: half of the pages name a picture with its size (a large card at that aspect, no picture to load), three
  /// in eight a title and a description (a compact card), the rest nothing (the plain card stays, as after a failed
  /// page). Jobs reach it only at rest, through the source's resolver window.
  ///
  /// Jobs start only at rest, so an answer due after 0.3-3 s rarely lands in a fling. The first page asked before the
  /// fling that grows its card is parked instead, and the fling's coast receives it (`coast()`), so every seed that asked
  /// one holds a growth until the momentum ends. After the fling (`stopParking(at:)`) nothing is parked, and a page
  /// parked but not received is due like the others.
  @MainActor
  final class HomeReplayPreviews: HomeResolverFeed {
    /// Pages asked for and not answered yet, with the virtual time their answer is due, in the order they were asked.
    private var waiting: [(url: String, due: Int64)] = []
    private var asked: Set<String> = []
    /// The page that waits for the fling's coast, and whether a page is still parked.
    private var parked: String?
    private var parks = true
    /// The virtual time of the replay (set by the harness before it asks for due answers).
    var now: Int64 = 0
    /// Pages answered.
    private(set) var answered = 0

    func send(_ input: ResolveScheduler.Input) {
      guard case .window(let visible, let ahead) = input else { return }
      for job in visible + ahead {
        guard case .preview(let url) = job, asked.insert(url).inserted else { continue }
        if parks, parked == nil, Self.preview(of: url) != nil {
          parked = url
        } else {
          waiting.append((url, now + 300 + Int64(Self.hash(url) % 2_700)))
        }
      }
    }

    /// In the fling's coast: the parked page's answer, once.
    func coast() -> [ResolveResult] {
      guard let url = parked else { return [] }
      parked = nil
      parks = false
      answered += 1
      return [.preview(url, Self.preview(of: url))]
    }

    /// The fling is over: nothing more is parked, and a page still parked is due from `time` like any other.
    func stopParking(at time: Int64) {
      parks = false
      if let url = parked { waiting.append((url, time + 300)) }
      parked = nil
    }

    func send(_ input: ResolveScheduler.Input, noteHints: [EventID: NoteHints]) {
      send(input)
    }

    /// The answers due by `time`, in the order they were asked.
    func due(by time: Int64) -> [ResolveResult] {
      now = max(now, time)
      let due = waiting.filter { $0.due <= time }
      guard !due.isEmpty else { return [] }
      waiting.removeAll { $0.due <= time }
      answered += due.count
      return due.map { .preview($0.url, Self.preview(of: $0.url)) }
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
#endif
