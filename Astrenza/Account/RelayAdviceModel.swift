import Compose
import Foundation
import NostrKit
import Observation
import SyncCore

/// The suggestions of "Your relays" (docs/spec.md, "Profile and relays"): what the account's sync knows of relays, and
/// the suggestions that were put away, which this device keeps with the account.
@MainActor @Observable
final class RelayAdviceModel {
  /// Nil until it was read.
  private var record: RelayRecord?
  /// When each was put away, by its id.
  private var restingSince: [String: Int64] = [:]
  @ObservationIgnored private let writer: AccountWriter
  /// The time now, in Unix seconds. Tests set it.
  @ObservationIgnored var now: () -> Int64 = { Int64(Date.now.timeIntervalSince1970) }
  private static let storeName = "relay-advice"

  init(writer: AccountWriter) { self.writer = writer }

  /// Reads what is known, each time the page opens.
  func open() async {
    record = await writer.sync?.relayRecord()
    let kept = try? writer.backend.records(for: writer.account)
      .accountSettings(name: Self.storeName, account: writer.account)
    restingSince = kept.flatMap { try? JSONDecoder().decode([String: Int64].self, from: $0) } ?? [:]
  }

  func lines(for list: [RelayListEntry]) -> [RelayAdvice] {
    guard let record else { return [] }
    return RelayAdvice.lines(for: list, knowing: record, resting: Set(restingSince.filter(isResting).keys))
  }

  /// One that cannot be kept comes back with the next launch.
  func putAway(_ advice: RelayAdvice) {
    restingSince = restingSince.filter(isResting)
    restingSince[advice.id] = now()
    guard let kept = try? JSONEncoder().encode(restingSince) else { return }
    try? writer.backend.records(for: writer.account)
      .saveAccountSettings(kept, name: Self.storeName, account: writer.account)
  }

  /// A clock set back keeps none away for longer.
  private func isResting(_ entry: (key: String, value: Int64)) -> Bool {
    (entry.value...entry.value + RelayAdvice.rest).contains(now())
  }
}
