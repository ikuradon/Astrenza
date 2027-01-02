import SyncCore

/// The time around a moment of which a list has everything somebody wrote, as far as relays said (docs/spec.md, "Posts
/// around a moment"). It begins empty at the moment and grows at its two ends, one question after another. What a
/// question brought shows once nothing is missing between it and what shows, so the list never puts two posts next to
/// each other between which others may be missing. Pure: the list's model asks the store and the relays.
///
/// It is kept with the list and told to nobody: the questions record no coverage (`QuerySpec.recordsCoverage`). Recorded,
/// a stretch in the middle of somebody's past would take the end of their profile down to it, and for somebody the
/// account follows move the second from which Home looks for what is missing, both with the posts above it unasked for.
public struct MomentStretch: Hashable, Sendable {
  public let moment: Int64
  /// The oldest second known: the one after the moment while none is.
  public private(set) var from: Int64
  /// The newest second known: the moment while none is.
  public private(set) var through: Int64
  /// Everything up to now was known when the newer end was looked at last. What is written after that goes on from it.
  public private(set) var reachesNow = false
  /// What the relays covered already, for whatever list.
  private var covered: [ClosedRange<Int64>] = []
  private var step: Step?
  private var span = Self.firstSpan

  /// Newer posts are asked for a stretch at a time, as relays answer from the newest down: of all there is above they
  /// would tell today's first, and nothing of the day after the moment. `rest`: what is still asked for, down from that
  /// second. `isLast`: its top was now when it was asked for. By the time of the answer that is some seconds ago, and
  /// would never be now again with a relay that takes longer than a second.
  private struct Step: Hashable {
    let top: Int64
    let isLast: Bool
    var rest: Int64
  }

  /// How long the first stretch of newer posts is; the next ones follow what came (`brought(_:)`).
  static let firstSpan: Int64 = 86_400
  static let leastSpan: Int64 = 3_600
  static let longestSpan: Int64 = 366 * 86_400

  public init(around moment: Int64) {
    (self.moment, from, through) = (moment, moment + 1, moment)
  }

  /// What is known; `nil`: nothing yet.
  public var known: ClosedRange<Int64>? { from <= through ? from...through : nil }

  /// Whether a post of this time may show. While what came since is asked for, its newest posts come first.
  public func holds(_ time: Int64) -> Bool { time >= from && (time <= through || reachesNow && step == nil) }

  /// Whether a post nearer to the moment than `distance` may be missing among the older ones; `nil`: than none at all.
  public func mayMissOlder(within distance: Int64?) -> Bool {
    older != nil && distance.map { from > moment - $0 } ?? true
  }

  /// The same among the newer ones.
  public func mayMissNewer(within distance: Int64?) -> Bool {
    !reachesNow && distance.map { through < moment + $0 } ?? true
  }

  /// Takes what the relays covered as known where it meets this stretch. What lies apart ends the next question.
  public mutating func take(covered ranges: [ClosedRange<Int64>]) {
    covered = ClosedRange.merged(ranges)
    meet()
  }

  private mutating func meet() {
    for range in covered where range.lowerBound <= through + 1 && range.upperBound >= from - 1 {
      from = min(from, range.lowerBound)
      through = max(through, range.upperBound)
    }
    if let step, step.rest <= through { self.step = nil }
  }

  // MARK: Older posts

  /// What to ask for next; `nil`: nothing older is left.
  public var older: ClosedRange<Int64>? {
    guard from > ProfileCoverage.queryFloor else { return nil }
    let below = covered.last { $0.upperBound < from - 1 }?.upperBound
    return (below.map { $0 + 1 } ?? ProfileCoverage.queryFloor)...(from - 1)
  }

  /// The question for `older` was answered. `cut`: a relay has more from this second down.
  public mutating func olderAnswered(cut: Int64?) {
    guard let older else { return }
    from = min(older.upperBound, max(older.lowerBound, cut.map { $0 + 1 } ?? older.lowerBound))
    meet()
  }

  // MARK: Newer posts

  /// What to ask for next, up to `target` at least when there is one; `nil`: everything up to now is known.
  public mutating func newer(now: Int64, atLeast target: Int64? = nil) -> ClosedRange<Int64>? {
    if let step { return through + 1...step.rest }
    guard through < now else {
      reachesNow = true
      return nil
    }
    let wanted = max(through + span, target ?? .min)
    let above = covered.first { $0.lowerBound > through + 1 }?.lowerBound ?? .max
    let top = min(now, wanted, above - 1)
    step = Step(top: top, isLast: top == now, rest: top)
    return through + 1...top
  }

  /// The question for `newer` was answered. `cut`: a relay has more from this second down, which is asked for next.
  /// Whether that stretch is whole now, so its posts may show.
  @discardableResult
  public mutating func newerAnswered(cut: Int64?, now: Int64) -> Bool {
    guard let step else { return true }
    if let cut, cut > through, cut < step.rest {
      self.step?.rest = cut
      return false
    }
    self.step = nil
    through = step.top
    meet()
    reachesNow = step.isLast || through >= now
    return true
  }

  /// How many posts the last whole stretch had: somebody who writes little has a longer one next, or a year of silence
  /// would take a question for each of its days.
  public mutating func brought(_ posts: Int) {
    switch posts {
    case 0: span = min(span * 4, Self.longestSpan)
    case ..<20: span = min(span * 2, Self.longestSpan)
    case 100...: span = max(span / 2, Self.leastSpan)
    default: break
    }
  }
}
