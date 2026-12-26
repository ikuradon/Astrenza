import AstrenzaCore

/// How it goes with the server, for the settings, the one quiet line and the lists.
public enum MediaServerState: Hashable, Sendable {
  /// Not asked in this run.
  case unknown
  case works
  /// It does not answer, is in trouble or had enough for now. Pictures go on without it, and it is asked again after a
  /// pause.
  case fails
  /// It does not take this phone. Pictures go on without it until the user does something about that.
  case refuses(MediaServerRefusal)
}

/// Whether the server is asked now. One that is down costs one short wait, not one for each picture, and one that
/// refuses the sign-in is not asked in vain for every picture.
public struct MediaServerGate: Sendable {
  /// After trouble, or after `silences` requests in a row without any answer.
  static let pause = Interval.minutes(1)
  static let silences = 3
  static let afterRefusal = Interval.hours(24)

  public private(set) var state = MediaServerState.unknown
  private var closedUntil: Instant?
  /// What the last try changed `closedUntil` from and to, until something is heard.
  private var lastTry: (from: Instant, to: Instant)?
  private var silent = 0
  /// What has to be answered well to end the trouble: what the server failed at. The status may be good all the same, as
  /// once the day's amount is used up, and so may be a page the server still knows while no picture comes.
  private var proof = Question.status

  /// What the server was asked for. A good answer says something of itself and of what stands before it.
  public enum Question: Int, Comparable, Sendable {
    case status
    /// What a linked page says of itself.
    case page
    case picture

    public static func < (one: Question, other: Question) -> Bool { one.rawValue < other.rawValue }
  }

  public init() {}

  /// All is well with the server, or it was not asked yet. What is only nice to have is asked for then alone.
  public var isOpen: Bool { closedUntil == nil }

  /// Whether one more request may go out; it is taken as sent. After a pause only one goes, and the others do without
  /// the server until that one was answered. `insists`: the user tapped this very picture and there is no other way.
  public mutating func mayAsk(now: Instant, insists: Bool = false) -> Bool {
    guard let until = closedUntil else { return true }
    guard now >= until || insists else { return false }
    let next = max(until, now + Self.pause)
    (closedUntil, lastTry) = (next, (until, next))
    return true
  }

  /// A request that went out while the server was not `isOpen` was stopped before an answer came, since its picture went
  /// by. That says nothing of the server, so the next one goes in its place.
  public mutating func tryWasStopped() {
    guard let lastTry, closedUntil == lastTry.to else { return }
    closedUntil = lastTry.from
  }

  public mutating func heard(_ reply: MediaServerReply, to question: Question = .picture, now: Instant) {
    silent = 0
    switch reply {
    case .fine, .noPicture, .wrongRequest:
      guard question >= proof else {
        // The page had the one try after the pause, and a picture has to have it, too.
        if question == .page, closedUntil != nil { closedUntil = now }
        return
      }
      (state, closedUntil, proof) = (.works, nil, .status)
    case .refused(let refusal):
      (state, closedUntil, proof) = (.refuses(refusal), now + Self.afterRefusal, .status)
    case .limited(let wait): fails(until: now + wait, question)
    // A pass that ended after it was just made: another one would not help.
    case .trouble, .passEnded: fails(until: now + Self.pause, question)
    }
  }

  private mutating func fails(until: Instant, _ question: Question) {
    (state, closedUntil, proof) = (.fails, until, max(proof, question))
    lastTry = nil
  }

  /// No answer came.
  public mutating func heardNothing(now: Instant) {
    silent += 1
    lastTry = nil
    guard closedUntil != nil || silent >= Self.silences else { return }
    closedUntil = max(closedUntil ?? now, now + Self.pause)
    if case .refuses = state { return }
    state = .fails
  }

  /// The phone is on another network: the silence of before says nothing about the server.
  public mutating func networkChanged() {
    if case .refuses = state { return }
    (closedUntil, silent) = (nil, 0)
  }
}
