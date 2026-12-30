/// When a pull ends and how the relays answered it (docs/spec.md, "A pull"): the one rule of every list, with all of its
/// times. It reads no clock: whoever drives it waits as long as it says.
///
/// A list also asks without a pull (the end of Mentions). Nobody holds the list down then, so the first relay is waited
/// for until it is through, however many pages it sends, and only the others have a limit.
public struct PullRule: Hashable, Sendable {
  public enum Times {
    /// How long a pull goes on at least: with relays that answer at once the planet would leave before it turned.
    public static let least = Duration.milliseconds(800)
    /// How long the other relays are waited for once one answered.
    public static let others = Duration.seconds(3)
    /// How long the first answer is waited for.
    public static let first = Duration.seconds(10)
    /// How long the list says that there is nothing new, and how long that something went wrong.
    public static let nothingNew = Duration.milliseconds(1_500)
    public static let problem = Duration.seconds(3)
  }

  public enum Input: Hashable, Sendable {
    case began
    /// A relay sent a page and goes on: an answer to a pull.
    case page
    /// A relay answered, whether it had something or not.
    case answered
    /// Everybody asked answered or was given up.
    case ended
    /// The wait asked for last is over.
    case timeIsUp
    /// The pull went on for as long as it does at least (`Times.least`), or whoever began it did not wait for its end.
    case seen
  }

  public enum Answer: Hashable, Sendable {
    case answered
    case silent
    case offline
  }

  /// Set once the pull is over.
  public private(set) var answer: Answer?
  private var isAnswered = false
  private var isSeen: Bool
  /// What it came to, once that is known.
  private var result: Answer?
  private let isPull: Bool

  public init(isPull: Bool = true) {
    self.isPull = isPull
    isSeen = !isPull
  }

  /// Returns how long to wait from now on, in place of the wait before; nil: that one goes on, or the pull is over.
  public mutating func handle(_ input: Input, isOffline: Bool) -> Duration? {
    guard answer == nil else { return nil }
    switch input {
    // The question's own end says why nobody answered, also without a network.
    case .began where !isPull, .page where !isPull: return nil
    case .began where !isOffline: return Times.first
    case .page, .answered:
      guard !isAnswered, result == nil else { return nil }
      isAnswered = true
      return Times.others
    case .began, .ended, .timeIsUp:
      result = result ?? (isAnswered ? .answered : isOffline ? .offline : .silent)
      // Nobody was asked, which is said at once.
      if input == .began { isSeen = true }
    case .seen: isSeen = true
    }
    if isSeen { answer = result }
    return nil
  }
}

/// What a list says when a pull ended and brought nothing it could show.
public enum PullResult: Hashable, Sendable {
  case nothingNew
  case noAnswer
  case noNetwork

  /// Nil: the new posts say it themselves. That nobody answered is said all the same: they were on this device.
  init?(_ answer: PullRule.Answer, hasNew: Bool) {
    switch answer {
    case .answered where hasNew: return nil
    case .answered: self = .nothingNew
    case .silent: self = .noAnswer
    case .offline: self = .noNetwork
    }
  }

  public var text: String {
    switch self {
    case .nothingNew: String(localized: "Nothing new")
    case .noAnswer: ProfileCoverage.noAnswer
    case .noNetwork: String(localized: "No network")
    }
  }

  var shown: Duration { self == .nothingNew ? PullRule.Times.nothingNew : PullRule.Times.problem }
}
