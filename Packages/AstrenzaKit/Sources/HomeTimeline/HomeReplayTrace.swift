import NostrKit

// Debug builds only (decision 0002, M2b-6b part 2: the real-data mode of the local gate).
#if DEBUG
  /// What the world loop's store held and inserted for one seed of the home workload. The UI test runner writes it and
  /// the app's debug replay mode reads it, so the app shows real-data batches without linking the world loop, the fake
  /// relays or the test signer. It is plain data: what the store held before the sync started, then every batch the
  /// store inserted, with its virtual time, the sync's gaps whenever they changed, and the gap loads run after the
  /// plan (UX-3), each with the batches it stored, delivered only when the replay taps that gap row. Events are kept
  /// as their JSON, exactly as signed.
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

    public init(
      seed: UInt64, authors: [PublicKey], initial: [Event], frames: [(at: Int64, events: [Event])], duration: Int64,
      gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])] = [], fills: [Fill] = []
    ) {
      self.seed = seed
      self.authors = authors.map(\.hex)
      self.initial = initial.map(Self.json)
      self.frames = frames.map { Frame(at: $0.at, events: $0.events.map(Self.json)) }
      self.duration = duration
      self.gapFrames = gapFrames.map { GapFrame(at: $0.at, gaps: Self.pairs($0.gaps)) }
      self.fills = fills.map(GapFill.init)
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
    }

    /// The trace with its events parsed; times or gaps out of bounds (`checkTimes()`, `checkGaps()`), or an author or
    /// an event that does not parse, are an error.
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
      return Decoded(
        seed: seed, authors: keys, initial: try Self.parse(initial), frames: parsed, duration: duration,
        gapFrames: gapFrames.map { ($0.at, Self.ranges($0.gaps)) }, fills: try decodedFills())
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
