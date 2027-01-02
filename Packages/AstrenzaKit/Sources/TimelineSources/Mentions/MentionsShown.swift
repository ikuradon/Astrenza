import NostrKit
import StoreCore
import ZapCore

/// What Mentions lists, as the user chooses it (docs/spec.md, "Mentions"). Whoever reads the store for it knows only the
/// kinds of event, so a choice for each kind would change nothing but this.
public enum MentionsShown: String, Codable, CaseIterable, Sendable {
  case everything
  /// What others wrote: replies, mentions and quotes.
  case written

  public var kinds: Set<Int> {
    switch self {
    case .everything: Set(MentionsFeed.kinds)
    case .written: [1]
    }
  }
}

/// How far the mentions of an account were seen, for each kind of event on its own: what a list leaves out was not seen in
/// it, and is as new as before when it lists that again.
public struct MentionsSeen: Hashable, Sendable {
  /// Everything down from here was seen.
  public private(set) var all: TimelineCursor
  /// The kinds that were seen further than that.
  public private(set) var further: [Int: TimelineCursor]

  public init(_ all: TimelineCursor, further: [Int: TimelineCursor] = [:]) {
    self.all = all
    self.further = further.filter { $0.value.lists(before: all) }
  }

  public static func above(second: Int64) -> MentionsSeen { MentionsSeen(.above(second: second)) }

  public subscript(kind: Int) -> TimelineCursor { further[kind] ?? all }

  /// How far a list of these kinds goes down at least, to show all that is new in it.
  public func oldest(of kinds: some Collection<Int>) -> TimelineCursor {
    kinds.map { self[$0] }.min { $1.lists(before: $0) } ?? all
  }

  /// After a list of `kinds` showed its newest entry. What was seen before stays so.
  public func seeing(_ newest: TimelineCursor, of kinds: Set<Int>) -> MentionsSeen {
    var further = further
    for kind in kinds where newest.lists(before: self[kind]) { further[kind] = newest }
    let seesAll = kinds.isSuperset(of: MentionsFeed.kinds) && newest.lists(before: all)
    return MentionsSeen(seesAll ? newest : all, further: further)
  }
}
