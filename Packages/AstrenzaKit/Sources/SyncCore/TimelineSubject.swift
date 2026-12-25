import NostrKit
import RelayCore
import StoreCore

/// Whose posts a timeline shows that is not a part of Home (docs/spec.md, "Timelines").
public enum TimelineSubject: Hashable, Sendable {
  /// What this person's own Home shows: whom they follow, and themselves.
  case home(of: PublicKey)
  /// Everybody's posts with the hashtag, in lower case (NIP-24), on the account's own read relays.
  case hashtag(String)

  /// Of a longer follow list the last ones are read: new follows are put at its end.
  public static let followLimit = 1000

  /// Every post of it the store holds, given the people it shows (none for a hashtag).
  public func filter(authors: [PublicKey]) -> Filter {
    switch self {
    case .home: Filter(authors: authors, kinds: [1, 6])
    case .hashtag(let hashtag): Filter(kinds: [1], tagValues: ["t": [hashtag]])
    }
  }
}

/// Why a hashtag's timeline is not read from one of the account's read relays now.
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
  /// It did not take the account's AUTH, in its own words, which may be none.
  case refused(String)

  /// What the machine is told of a relay without a subscription to spare.
  public static let noRoomWords = "no subscription left beside Home's"

  /// The machine keeps why a relay cannot serve the account as words. The app's own become a case, which a screen says
  /// in the user's language; only a relay's are shown as they are.
  init(cannotServe words: String) {
    switch words {
    case AuthMachine.withoutSigner: self = .noSigner
    case AuthMachine.declined, AuthMachine.notPermitted, AuthMachine.noLongerPermitted: self = .authNotAllowed
    case Self.noRoomWords: self = .noRoom
    default: self = .refused(String(words.trimmingPrefix(AuthMachine.refusedByRelay)))
    }
  }
}

/// Lets the sync machine, which plans by author, read a hashtag: each relay gets a made-up author of its own, read from
/// that relay alone. So the machine asks every relay for all of the time, and a stretch counts as read only once each
/// relay sent it, since no relay stands in for another when anybody may have written. On the wire and in the store the
/// made-up author is the hashtag's condition; no name of one leaves this type but to the machine.
public struct HashtagMask: Hashable, Sendable {
  /// Notes only: a repost has no tag of its own, and a deletion names no hashtag.
  public static let kinds = [1]

  public let hashtag: String
  private var names: [RelayURL: PublicKey] = [:]

  public init(hashtag: String) { self.hashtag = hashtag }

  private var wire: Filter { Filter(kinds: Self.kinds, tagValues: ["t": [hashtag]]) }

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

  /// Those of `relays` the machine does not read or does not reach now, and why.
  public func leftOut(of relays: [RelayURL], by machine: SyncMachine) -> [RelayURL: LeftOutReason] {
    let read = Set(machine.plan.relays)
    let left = Set(relays).filter { !read.contains($0) || !machine.isReached($0) }
    return Dictionary(
      uniqueKeysWithValues: left.map { relay in
        if read.contains(relay) { return (relay, Self.notReached(machine.statuses[relay])) }
        let reason = names[relay].flatMap { machine.plan.unrouted[$0] } ?? .outsideBudget
        return (relay, machine.cannotServe[relay].map(LeftOutReason.init(cannotServe:)) ?? .unrouted(reason))
      })
  }

  /// A relay the plan reads, and why nothing comes from it.
  private static func notReached(_ status: RelayStatus?) -> LeftOutReason {
    guard let status, status.link != .open else { return status == nil ? .notConnected : .waitsForAuth }
    return status.failures > 0 ? .unrouted(.unreachable) : .notConnected
  }

  /// What the store holds of the hashtag's coverage on these relays, as the machine reads it.
  public mutating func coverage(_ stored: ShapeCoverage, relays: [RelayURL]) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: Self.kinds)
    for relay in relays {
      let shape = Filter(authors: [name(of: relay)], kinds: Self.kinds).shape
      for range in stored.covered(wire.shape, on: relay) {
        snapshot.record(
          CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
      }
    }
    return snapshot
  }

  // MARK: To the machine

  /// What a relay sent, by the relay's name: a write that failed cuts what the machine claims there. Posts without the
  /// hashtag, which other requests brought, are none of its business.
  public func masked(_ input: SyncInput) -> SyncInput {
    switch input {
    case .events(let relay, let id, let events, let unstored):
      guard let name = names[relay] else { return .events(relay, id, [], unstored: []) }
      let filter = wire
      let own = events.filter(filter.matches).map { $0.written(by: name) }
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
