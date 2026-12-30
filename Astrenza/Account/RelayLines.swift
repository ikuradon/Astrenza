import Foundation
import NostrKit
import RelayCore
import StoreCore
import SyncCore
import TimelineSources

/// What asking for a stretch of time came to, on one relay or on all.
enum RelayAnswer: Equatable {
  /// It was asked for from its newest second down to this one.
  case asked(downTo: Int64)
  /// No answer, with what the end row says.
  case silent(String)
}

/// A stretch of time to ask for.
struct RelayStretch {
  let window: ClosedRange<Int64>
  /// The seconds asked for again below what a relay was asked for before.
  let lead: Int64
  /// For each relay at most.
  let questions: Int
}

/// The relays of one question. One may be asked for several things: it has answered with the last of them.
private struct AskedRelays {
  private var left: [RelayURL: Int]

  init(_ specs: [QuerySpec]) {
    left = Dictionary(specs.compactMap { $0.relays?.first }.map { ($0, 1) }, uniquingKeysWith: +)
  }

  /// Nil: it still has something to answer.
  mutating func answered(_ relay: RelayURL?) -> RelayAnswers? {
    guard let relay, let count = left[relay] else { return nil }
    left[relay] = count - 1
    return count > 1 ? nil : RelayAnswers(asked: Set(left.keys), answered: [relay])
  }
}

/// Asks relays others write to for what they were not asked for yet. An event can reach a relay long after its date (a
/// client that was offline, a relay that was down), so each is asked on its own and again for what lies a little below.
/// What a relay was asked for is in the store's coverage of that relay: one that is slow, down or not asked on mobile
/// data is asked later for what it was not asked for, however far the others are, and a question that was cut goes on
/// where it stopped.
@MainActor
final class RelayLines {
  private let host: PullHost
  /// What each relay is asked, one question at a time.
  private var lines: [QuerySpec: Task<Void, Never>] = [:]

  init(_ host: PullHost) { self.host = host }

  /// Asks for what was not asked for of the stretch, each spec on the one relay it names and whatever window it has.
  /// Returns down to where all of those have it that answered: all relays, or those that did while `given` waits for
  /// them (without one, the rule of a question nobody pulled for: `PullRule`). The others go on, and what they bring
  /// shows when it comes. `nil`: the run that asked ended (`isCurrent`).
  func ask(
    _ specs: [QuerySpec], for stretch: RelayStretch, of sync: any AccountSync, until given: PullRound? = nil,
    while isCurrent: @escaping @MainActor () -> Bool
  ) async -> RelayAnswer? {
    guard !specs.isEmpty else { return .silent(String(localized: "No relay to ask")) }
    let round = given ?? PullRound(host, isPull: false)
    let (answers, answer) = AsyncStream.makeStream(of: (relay: RelayURL?, answer: RelayAnswer?).self)
    var asked = AskedRelays(specs)
    for var spec in specs {
      (spec.since, spec.until) = (0, nil)
      let before = lines[spec]
      lines[spec] = Task { [spec] in
        await before?.value
        let one = await Self.ask(spec, for: stretch, of: sync, while: isCurrent) { round.hear(.page) }
        answer.yield((spec.relays?.first, one))
      }
    }
    var (heard, reached, silent) = (0, Int64?.none, String?.none)
    Task {
      await round.over()
      answer.finish()
    }
    for await (relay, one) in answers {
      heard += 1
      switch one {
      case .asked(let second):
        reached = max(reached ?? second, second)
        if let there = asked.answered(relay) { round.tell(there) }
        round.hear(.answered)
      case .silent(let reason): silent = silent ?? reason
      case nil: break
      }
      if heard == specs.count { break }
    }
    if given == nil { round.hear(.ended) }
    guard isCurrent() else { return nil }
    return reached.map { .asked(downTo: $0) } ?? .silent(silent ?? ProfileCoverage.noAnswer)
  }

  /// Asks one relay for what it was not asked for of the stretch, the newest first, and again for the `lead` below what
  /// it was asked for. What it sends comes as the store's batches.
  private static func ask(
    _ asked: QuerySpec, for stretch: RelayStretch, of sync: any AccountSync, while isCurrent: @MainActor () -> Bool,
    sent: @MainActor () -> Void
  ) async -> RelayAnswer? {
    let (window, lead) = (stretch.window, stretch.lead)
    var spec = asked
    spec.asksAgain = true
    (spec.since, spec.until) = (window.lowerBound, window.upperBound)
    var asked = await sync.queryCoverage(spec, leavingOut: []).compactMap { range in
      range.upperBound - lead < range.lowerBound ? nil : range.lowerBound...(range.upperBound - lead)
    }
    for _ in 0..<stretch.questions {
      guard let hole = GapReport.subtract(asked, from: window).last else { break }
      (spec.since, spec.until) = (hole.lowerBound, hole.upperBound)
      var end: QueryEnd?
      questions: for await update in await sync.query(spec, readsLocal: false) {
        switch update {
        case .answered: sent()
        case .ended(let ended):
          end = ended
          break questions
        case .local, .stored, .found: break
        }
      }
      guard let end, isCurrent() else { return nil }
      // Its pages are in its coverage, down to where they stopped, unless it did not answer.
      guard let top = await sync.queryCoverage(spec, leavingOut: []).last, top.upperBound == hole.upperBound else {
        guard hole.upperBound == window.upperBound else { break }
        return .silent(ProfileCoverage.failure(end, grew: false) ?? ProfileCoverage.noAnswer)
      }
      asked = ClosedRange.merged(asked + [top])
    }
    return .asked(downTo: GapReport.subtract(asked, from: window).last.map { $0.upperBound + 1 } ?? window.lowerBound)
  }
}
