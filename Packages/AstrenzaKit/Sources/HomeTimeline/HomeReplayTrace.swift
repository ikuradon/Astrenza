import NostrKit

// Debug builds only (decision 0002, M2b-6b part 2: the real-data mode of the local gate).
#if DEBUG
  /// What the world loop's store held and inserted for one seed of the home workload. The UI test runner writes it and
  /// the app's debug replay mode reads it, so the app shows real-data batches without linking the world loop, the fake
  /// relays or the test signer. It is plain data: what the store held before the sync started, then every batch the
  /// store inserted, with its virtual time, the sync's gaps whenever they changed, and the gap loads run after the
  /// plan (UX-3), each with the batches it stored, delivered only when the replay taps that gap row, the notes only
  /// a note lookup stores, stored when the replay's source asks for one, and the spare top inserts a repeated fling
  /// attempt stores in its coast. Events are kept as their JSON, exactly as signed.
  public struct HomeReplayTrace: Codable, Sendable, Equatable {
    public struct Frame: Codable, Sendable, Equatable {
      /// Virtual milliseconds from the start.
      public let at: Int64
      /// The batch the store inserted by then, in write order.
      public let events: [String]

      public init(at: Int64, events: [String]) {
        self.at = at
        self.events = events
      }
    }

    /// Virtual milliseconds of the world per display frame (as in the app's unit test workload).
    public static let frameStep: Int64 = 50
    /// The longest trace the replay plays, in virtual milliseconds (ten minutes): far above what the recorder writes
    /// (the plan's 60 s and the settle), and small enough that the replay's clock and its waits stay bounded.
    public static let maximumDuration: Int64 = 600_000

    public let seed: UInt64
    /// The home authors, hex.
    public let authors: [String]
    /// What the store held before the sync started (an earlier session's events).
    public let initial: [String]
    /// The store's batches, in time order; frames without a batch are left out.
    public let frames: [Frame]
    /// Virtual milliseconds the trace covers.
    public let duration: Int64
    /// The sync's gaps, at each frame where they changed (UX-3).
    public let gapFrames: [GapFrame]
    /// The gap loads run after the plan, in order.
    public let fills: [GapFill]
    /// The notes no relay holds and a lookup by id stores (`HomeWorldPlan.lookedUp`: a stranger's notes the history
    /// quotes or reposts): the replay stores one when the source's lookup asks for it.
    public let lookedUp: [String]
    /// Spare notes newer than every other event of the trace, each by a home author: a repeated attempt of the fling
    /// step stores the next one in its coast, so every attempt that counts has a top insert of its own to hold, even
    /// when an earlier attempt that did not count held the trace's (`checkedCoastInserts(besides:)`).
    public let coastInserts: [String]
    /// Notes newer than every other event of the trace, the spare top inserts included, each by a home author: the
    /// relaunch step stores them before the relaunch reads its window, so more posts are above the saved one than the
    /// window reads, and the relaunch shows the scan row (`checkedRelaunchInserts(besides:authors:)`).
    public let relaunchInserts: [String]

    public init(
      seed: UInt64, authors: [PublicKey], initial: [Event], frames: [(at: Int64, events: [Event])], duration: Int64,
      gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])] = [], fills: [Fill] = [], lookedUp: [Event] = [],
      coastInserts: [Event] = [], relaunchInserts: [Event] = []
    ) {
      self.seed = seed
      self.authors = authors.map(\.hex)
      self.initial = initial.map(Self.json)
      self.frames = frames.map { Frame(at: $0.at, events: $0.events.map(Self.json)) }
      self.duration = duration
      self.gapFrames = gapFrames.map { GapFrame(at: $0.at, gaps: Self.pairs($0.gaps)) }
      self.fills = fills.map(GapFill.init)
      self.lookedUp = lookedUp.map(Self.json)
      self.coastInserts = coastInserts.map(Self.json)
      self.relaunchInserts = relaunchInserts.map(Self.json)
    }

    /// The event's JSON as received or signed (a parsed event's bytes are UTF-8; anything else is written empty, which
    /// the replay refuses).
    static func json(_ event: Event) -> String { String(validating: event.rawJSON, as: UTF8.self) ?? "" }

    /// The trace with its events parsed and its times checked (`decoded()` makes the only ones).
    public struct Decoded: Sendable {
      public let seed: UInt64
      public let authors: [PublicKey]
      public let initial: [Event]
      public let frames: [(at: Int64, events: [Event])]
      public let duration: Int64
      public let gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])]
      public let fills: [Fill]
      public let lookedUp: [Event]
      public let coastInserts: [Event]
      public let relaunchInserts: [Event]
    }

    public enum DecodingError: Error, Equatable {
      case author(String)
      case event(String)
      /// The duration is negative or above `maximumDuration`.
      case duration(Int64)
      /// The frame at `index` is at a negative time, not after the frame before it, or after the duration.
      case frameTime(index: Int, at: Int64)
      /// The gap frame at `index` is out of bounds (`checkGaps()`).
      case gapFrame(index: Int, String)
      /// The gap load at `index` is out of bounds (`checkGaps()`).
      case fill(index: Int, String)
      /// The looked-up notes are out of bounds, or the note at `index` is not a kind 1 note no other part of the trace
      /// holds, once (`decodedLookedUp(besides:)`).
      case lookedUp(index: Int, String)
      /// The spare top inserts are out of bounds, or the note at `index` is not a kind 1 note of a home author, newer
      /// than every other event and the spares before it, that no other part of the trace holds
      /// (`checkedCoastInserts(besides:)`).
      case coastInsert(index: Int, String)
      /// The relaunch's notes are out of bounds, or the note at `index` is not a kind 1 note of a home author, newer
      /// than every other event and the note before it, that no other part of the trace holds
      /// (`checkedRelaunchInserts(besides:authors:)`).
      case relaunchInsert(index: Int, String)
    }

    /// The trace with its events parsed; times or gaps out of bounds (`checkTimes()`, `checkGaps()`), looked-up notes
    /// out of bounds (`decodedLookedUp(besides:)`), spare top inserts out of bounds (`checkedCoastInserts(besides:)`),
    /// the relaunch's notes out of bounds (`checkedRelaunchInserts(besides:authors:)`), or an author or an event that
    /// does not parse, are an error.
    public func decoded() throws(DecodingError) -> Decoded {
      try checkTimes()
      try checkGaps()
      var keys: [PublicKey] = []
      for hex in authors {
        guard let key = PublicKey(hex: hex) else { throw .author(hex) }
        keys.append(key)
      }
      var parsed: [(at: Int64, events: [Event])] = []
      for frame in frames { parsed.append((frame.at, try Self.parse(frame.events))) }
      let first = try Self.parse(initial)
      let loads = try decodedFills()
      let held = first + parsed.flatMap(\.events) + loads.flatMap { $0.batches.flatMap(\.self) }
      let notes = try decodedLookedUp(besides: held)
      let spares = try checkedCoastInserts(besides: held + notes, authors: Set(keys))
      return Decoded(
        seed: seed, authors: keys, initial: first, frames: parsed, duration: duration,
        gapFrames: gapFrames.map { ($0.at, Self.ranges($0.gaps)) }, fills: loads, lookedUp: notes,
        coastInserts: spares,
        relaunchInserts: try checkedRelaunchInserts(besides: held + notes + spares, authors: Set(keys)))
    }

    /// The most notes a trace may hold for lookups: far above what the recorder writes (a few dozen), and small enough
    /// that the replay's work stays bounded.
    public static let maximumLookedUp = 1_024

    /// The looked-up notes parsed: at most `maximumLookedUp`, each a kind 1 note, once, and none of `held` (the first
    /// page's, the batches' and the gap loads' events), so storing one on a lookup never meets a stored copy. Their
    /// signatures are verified when the replay opens the trace (`HomeReplayFeed`).
    func decodedLookedUp(besides held: [Event]) throws(DecodingError) -> [Event] {
      guard lookedUp.count <= Self.maximumLookedUp else {
        throw .lookedUp(index: lookedUp.count, "more than \(Self.maximumLookedUp) notes")
      }
      let notes = try Self.parse(lookedUp)
      var seen = Set(held.map(\.id))
      for (index, note) in notes.enumerated() {
        guard note.kind == 1 else { throw .lookedUp(index: index, "kind \(note.kind), not a note") }
        guard seen.insert(note.id).inserted else {
          throw .lookedUp(index: index, "\(note.id.hex.prefix(16)) is held twice")
        }
      }
      return notes
    }

    /// The times the replay plays by: a duration from 0 to `maximumDuration`, and frames at increasing times from 0
    /// through the duration. Checked before playback, so the replay's clock never meets a time outside them.
    public func checkTimes() throws(DecodingError) {
      guard duration >= 0, duration <= Self.maximumDuration else { throw .duration(duration) }
      var previous: Int64 = -1
      for (index, frame) in frames.enumerated() {
        guard frame.at > previous, frame.at <= duration else { throw .frameTime(index: index, at: frame.at) }
        previous = frame.at
      }
    }

    static func parse(_ texts: [String]) throws(DecodingError) -> [Event] {
      var events: [Event] = []
      for text in texts {
        guard let event = try? Event(json: text) else { throw .event(String(text.prefix(80))) }
        events.append(event)
      }
      return events
    }

    /// The name of a seed's trace file.
    public static func fileName(seed: UInt64) -> String { "home-replay-\(seed).json" }
  }
#endif
