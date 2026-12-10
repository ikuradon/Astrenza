import NostrKit

// Debug builds only (decision 0002, M2b-6b part 2: the real-data mode of the local gate).
#if DEBUG
  /// What the world loop's store held and inserted for one seed of the home workload. The UI test runner writes it and
  /// the app's debug replay mode reads it, so the app shows real-data batches without linking the world loop, the fake
  /// relays or the test signer. It is plain data: what the store held before the sync started, then every batch the
  /// store inserted, with its virtual time. Events are kept as their JSON, exactly as signed.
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

    public let seed: UInt64
    /// The home authors, hex.
    public let authors: [String]
    /// What the store held before the sync started (an earlier session's events).
    public let initial: [String]
    /// The store's batches, in time order; frames without a batch are left out.
    public let frames: [Frame]
    /// Virtual milliseconds the trace covers.
    public let duration: Int64

    public init(
      seed: UInt64, authors: [PublicKey], initial: [Event], frames: [(at: Int64, events: [Event])], duration: Int64
    ) {
      self.seed = seed
      self.authors = authors.map(\.hex)
      self.initial = initial.map(Self.json)
      self.frames = frames.map { Frame(at: $0.at, events: $0.events.map(Self.json)) }
      self.duration = duration
    }

    /// The event's JSON as received or signed (a parsed event's bytes are UTF-8; anything else is written empty, which
    /// the replay refuses).
    static func json(_ event: Event) -> String { String(validating: event.rawJSON, as: UTF8.self) ?? "" }

    /// The trace with its events parsed.
    public struct Decoded: Sendable {
      public let seed: UInt64
      public let authors: [PublicKey]
      public let initial: [Event]
      public let frames: [(at: Int64, events: [Event])]
      public let duration: Int64
    }

    public enum DecodingError: Error, Equatable {
      case author(String)
      case event(String)
    }

    /// The trace with its events parsed; an author or an event that does not parse is an error.
    public func decoded() throws(DecodingError) -> Decoded {
      var keys: [PublicKey] = []
      for hex in authors {
        guard let key = PublicKey(hex: hex) else { throw .author(hex) }
        keys.append(key)
      }
      var parsed: [(at: Int64, events: [Event])] = []
      for frame in frames { parsed.append((frame.at, try Self.parse(frame.events))) }
      return Decoded(seed: seed, authors: keys, initial: try Self.parse(initial), frames: parsed, duration: duration)
    }

    private static func parse(_ texts: [String]) throws(DecodingError) -> [Event] {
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
