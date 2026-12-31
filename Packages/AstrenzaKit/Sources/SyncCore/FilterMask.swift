import NostrKit
import RelayCore
import StoreCore

/// Why a timeline that is not made of people is not read from one of its relays now.
public enum LeftOutReason: Hashable, Sendable {
  case unrouted(UnroutedReason)
  case notConnected
  case waitsForAuth
  /// It wants AUTH, and the account has nothing to sign with.
  case noSigner
  /// It wants AUTH, and the user does not allow it there.
  case authNotAllowed
  /// Home holds every subscription the relay gives.
  case noRoom
  /// The timeline names it, and with "My relays only" none but the account's own read relays are read.
  case notOwn
  /// It did not take the account's AUTH, in its own words, which may be none.
  case refused(String)
  /// Of a search: it does not say that it searches (NIP-50).
  case doesNotSearch
  /// Of a search: what it found did not come newest first, and nothing older can be asked for below that.
  case sortsByFit
  /// Of a search: it did not take it, in its own words, which may be none.
  case searchRefused(String)

  /// What the machine is told of a relay without a subscription to spare.
  public static let noRoomWords = "no subscription left beside Home's"
  /// And of one that does not search, whose answer is not newest first, or that refused the search.
  public static let doesNotSearchWords = "the relay does not say that it searches"
  static let sortsByFitWords = "the relay does not list what it finds newest first"
  static let searchRefusedWords = "search refused: "

  /// The machine keeps why a relay cannot serve the account as words. The app's own become a case, which a screen says
  /// in the user's language; only a relay's are shown as they are.
  init(cannotServe words: String) {
    switch words {
    case AuthMachine.withoutSigner, AuthMachine.needsSigner: self = .noSigner
    case AuthMachine.declined, AuthMachine.notPermitted, AuthMachine.noLongerPermitted: self = .authNotAllowed
    case Self.noRoomWords: self = .noRoom
    case Self.doesNotSearchWords: self = .doesNotSearch
    case Self.sortsByFitWords: self = .sortsByFit
    case _ where words.hasPrefix(Self.searchRefusedWords):
      self = .searchRefused(String(words.dropFirst(Self.searchRefusedWords.count)))
    default: self = .refused(String(words.trimmingPrefix(AuthMachine.refusedByRelay)))
    }
  }
}

/// Lets the sync machine, which plans by author, read any filter, a hashtag's for one: each relay gets a made-up author
/// of its own, read from that relay alone. So the machine asks every relay for all of the time, and a stretch counts as
/// read only once each relay sent it, since no relay stands in for another when anybody may have written. On the wire and
/// in the store the made-up author is the filter; no name of one leaves this type but to the machine.
public struct FilterMask: Hashable, Sendable {
  /// What the relays are asked for, and what the store keeps their coverage by.
  public let wire: Filter
  private var names: [RelayURL: PublicKey] = [:]

  /// `posts`: without times or a limit. The deletions by the same people come with them, unless a tag or a search is
  /// asked for: a deletion names none of those tags, and no words.
  public init(_ posts: Filter) {
    var wire = posts
    if posts.tagValues.isEmpty, posts.search == nil { wire.kinds = ((posts.kinds ?? []) + [5]).sorted() }
    self.wire = wire
  }

  public var kinds: [Int] { wire.kinds ?? [] }

  // MARK: The plan

  /// The routes of `relays`, in the relays' order: one author each.
  public mutating func routes(_ relays: [RelayURL]) -> [AuthorRoute] {
    relays.map { AuthorRoute(author: name(of: $0), relays: [$0], source: .relayList) }
  }

  /// A relay keeps its name, so what the machine holds of it stays its own when the list of relays changes.
  private mutating func name(of relay: RelayURL) -> PublicKey {
    if let name = names[relay] { return name }
    let number = names.count + 1
    let bytes = (0..<PublicKey.byteCount).map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
    guard let name = PublicKey(bytes: bytes) else { preconditionFailure("a key has \(PublicKey.byteCount) bytes") }
    names[relay] = name
    return name
  }

  /// Those of `relays` the machine does not read or tries in vain now, and why; also those a search asks again.
  public func leftOut(of relays: [RelayURL], by machine: SyncMachine) -> [RelayURL: LeftOutReason] {
    let read = Set(machine.plan.relays)
    let said = machine.search.saidBefore
    let left = Set(relays).filter {
      !read.contains($0) || !machine.isReached($0) || machine.isTriedInVain($0) || said[$0] != nil
    }
    return Dictionary(
      uniqueKeysWithValues: left.map { relay in
        if read.contains(relay) {
          let status = machine.statuses[relay]
          let reaches = status.map { $0.failures == 0 || $0.link == .open } ?? true
          let before = reaches ? said[relay].map(LeftOutReason.init(cannotServe:)) : nil
          return (
            relay, before ?? (machine.isTriedInVain(relay) ? .unrouted(.unreachable) : Self.notReached(status))
          )
        }
        let reason = names[relay].flatMap { machine.plan.unrouted[$0] } ?? .outsideBudget
        return (relay, machine.cannotServe[relay].map(LeftOutReason.init(cannotServe:)) ?? .unrouted(reason))
      })
  }

  /// A relay the plan reads, and why nothing comes from it.
  private static func notReached(_ status: RelayStatus?) -> LeftOutReason {
    status?.link == .open ? .waitsForAuth : .notConnected
  }

  /// What the store holds of the filter's coverage on these relays, as the machine reads it.
  public mutating func coverage(_ stored: ShapeCoverage, relays: [RelayURL]) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: kinds)
    for relay in relays {
      let shape = Filter(authors: [name(of: relay)], kinds: kinds).shape
      for range in stored.covered(wire.shape, on: relay) {
        snapshot.record(
          CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
      }
    }
    return snapshot
  }

  // MARK: To the machine

  /// What a relay sent, by the relay's name: a write that failed cuts what the machine claims there. Posts that do
  /// not fit, which other requests brought, are none of its business; of a search, none that another request brought
  /// (`isOwn` false): whether they fit is known only from the relay.
  public func masked(_ input: SyncInput, isOwn: Bool = true) -> SyncInput {
    switch input {
    case .events(let relay, let id, let events, let unstored):
      guard let name = names[relay], isOwn || wire.search == nil else { return .events(relay, id, [], unstored: []) }
      let filter = wire
      let own = events.filter(filter.admits).map { $0.written(by: name) }
      let ids = Set(own.map(\.id))
      return .events(relay, id, own, unstored: unstored.filter(ids.contains))
    case .coverageRecorded(let interval): return .coverageRecorded(masked(interval))
    default: return input
    }
  }

  private func masked(_ interval: CoverageInterval) -> CoverageInterval {
    guard let name = names[interval.relay] else { return interval }
    return CoverageInterval(
      relay: interval.relay, shape: Filter(authors: [name], kinds: interval.shape.kinds).shape, since: interval.since,
      until: interval.until)
  }

  // MARK: From the machine

  /// What the shell sends and stores.
  public func unmasked(_ command: SyncCommand) -> SyncCommand {
    switch command {
    case .submit(let relay, var spec):
      spec.filters = spec.filters.map { filter in
        var asked = wire
        (asked.since, asked.until, asked.limit) = (filter.since, filter.until, filter.limit)
        return asked
      }
      return .submit(relay, spec)
    case .recordFilterShape(let relay, _): return .recordFilterShape(relay, wire.shape)
    case .recordCompleted(let interval): return .recordCompleted(unmasked(interval))
    case .withdrawCoverage(let interval): return .withdrawCoverage(unmasked(interval))
    default: return command
    }
  }

  private func unmasked(_ interval: CoverageInterval) -> CoverageInterval {
    CoverageInterval(relay: interval.relay, shape: wire.shape, since: interval.since, until: interval.until)
  }
}

extension Event {
  fileprivate func written(by author: PublicKey) -> Event {
    Event(id: id, pubkey: author, createdAt: createdAt, kind: kind, tags: tags, content: content, sig: sig)
  }
}
