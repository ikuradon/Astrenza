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
  private var silent = 0
  /// An answer for a picture said that none come now. The status may be good all the same, as once the day's amount is
  /// used up, so only a picture ends this.
  private var picturesFail = false

  public init() {}

  /// Whether one more request may go out; it is taken as sent. After a pause only one goes, and the others do without
  /// the server until that one was answered. `insists`: the user tapped this very picture and there is no other way.
  public mutating func mayAsk(now: Instant, insists: Bool = false) -> Bool {
    guard let until = closedUntil else { return true }
    guard now >= until || insists else { return false }
    closedUntil = max(until, now + Self.pause)
    return true
  }

  /// `ofPicture` false: the answer was the status.
  public mutating func heard(_ reply: MediaServerReply, ofPicture: Bool = true, now: Instant) {
    silent = 0
    switch reply {
    case .fine, .noPicture, .wrongRequest:
      guard ofPicture || !picturesFail else { return }
      (state, closedUntil, picturesFail) = (.works, nil, false)
    case .refused(let refusal):
      (state, closedUntil, picturesFail) = (.refuses(refusal), now + Self.afterRefusal, false)
    case .limited(let wait): fails(until: now + wait, ofPicture)
    // A pass that ended after it was just made: another one would not help.
    case .trouble, .passEnded: fails(until: now + Self.pause, ofPicture)
    }
  }

  private mutating func fails(until: Instant, _ ofPicture: Bool) {
    (state, closedUntil, picturesFail) = (.fails, until, picturesFail || ofPicture)
  }

  /// No answer came.
  public mutating func heardNothing(now: Instant) {
    silent += 1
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
