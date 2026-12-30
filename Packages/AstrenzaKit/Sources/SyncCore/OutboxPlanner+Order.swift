import NostrKit
import RelayCore

// The choice step by step, and the order in which the chosen relays are asked.
extension OutboxPlanner {
  /// The resume order: the account's own read relays first, then the relays by how many people they are read for, each
  /// in plan order where that is equal. A resume pages a few relays at once in this order, so the first ones reach as
  /// many people as they can.
  public static func burstOrder(_ plan: OutboxPlan, own: Set<RelayURL> = []) -> [RelayURL] {
    let people = plan.authorsByRelay.mapValues(\.count)
    return plan.relays.enumerated().sorted { lhs, rhs in
      let (left, right) = (lhs.element, rhs.element)
      if own.contains(left) != own.contains(right) { return own.contains(left) }
      let (first, second) = (people[left, default: 0], people[right, default: 0])
      return first != second ? first > second : lhs.offset < rhs.offset
    }.map(\.element)
  }
}

/// What each relay not chosen yet would bring: kept from one choice to the next, since a plan of sixty relays for a
/// thousand people would otherwise count everybody's relays sixty times.
struct RelayGains {
  /// How many authors would get their first relay by it, and how many any relay they still need.
  private struct Gain {
    var first = 0
    var any = 0
  }

  private let usable: [PublicKey: [RelayURL]]
  private var gains: [RelayURL: Gain] = [:]
  private var authorsOf: [RelayURL: [PublicKey]] = [:]
  /// How many relays each author still needs, and who has none.
  private var needs: [PublicKey: Int] = [:]
  private var withoutAny: Set<PublicKey> = []

  init(_ authors: [PublicKey], usable: [PublicKey: [RelayURL]], redundancy: Int, chosen: [RelayURL]) {
    self.usable = usable
    for author in authors {
      let relays = usable[author] ?? []
      guard !relays.isEmpty else { continue }
      needs[author] = min(redundancy, relays.count)
      withoutAny.insert(author)
      for relay in relays {
        authorsOf[relay, default: []].append(author)
        gains[relay, default: Gain()].first += 1
        gains[relay, default: Gain()].any += 1
      }
    }
    for relay in chosen { chose(relay) }
  }

  /// The relay that brings the most, ties to an open one and then to the lower URL; nil when none brings anybody one.
  func best(open: Set<RelayURL>, where mayBeChosen: (RelayURL) -> Bool) -> RelayURL? {
    var best: (relay: RelayURL, gain: Gain)?
    for (relay, gain) in gains where gain.any > 0 && mayBeChosen(relay) {
      guard let other = best else {
        best = (relay, gain)
        continue
      }
      let isBetter =
        (gain.first, gain.any) != (other.gain.first, other.gain.any)
        ? (gain.first, gain.any) > (other.gain.first, other.gain.any)
        : OutboxPlanner.before(relay, other.relay, open: open)
      if isBetter { best = (relay, gain) }
    }
    return best?.relay
  }

  mutating func chose(_ chosen: RelayURL) {
    gains[chosen] = nil
    for author in authorsOf.removeValue(forKey: chosen) ?? [] {
      guard let need = needs[author], need > 0 else { continue }
      needs[author] = need - 1
      let hadNone = withoutAny.remove(author) != nil
      for relay in usable[author] ?? [] where gains[relay] != nil {
        if hadNone { gains[relay]?.first -= 1 }
        if need == 1 { gains[relay]?.any -= 1 }
      }
    }
  }
}
