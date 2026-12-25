import Compose
import Foundation
import NostrCrypto
import NostrKit
import Sync

/// The account's lists of people (docs/spec.md, "Lists"), each changed on top of its newest version, like its follow
/// list.
extension AccountWriter {
  /// Never on the version this device holds alone: a list is replaced as a whole, and an old one would take back
  /// everything changed since with another app.
  func change(
    _ list: EventCoordinate, _ change: (Event, Int64) -> EventDraft?
  ) async throws(WriteProblem) {
    try await writeList { () async throws(WriteProblem) in
      guard let sync else { throw .notReady }
      let newest: Event
      switch await sync.newest(list) {
      case .newest(let event): newest = event
      case .none: throw .listGone
      case .unknown(let silent): throw .listUnknown(silent: silent)
      }
      try await publish { createdAt in change(newest, createdAt) }
    }
  }

  /// Its address is a random one, so it takes no other list's place.
  func makeList(titled title: String, with people: [PublicKey]) async throws(WriteProblem) {
    let identifier = UUID().uuidString.lowercased()
    try await writeList { () async throws(WriteProblem) in
      try await publish { createdAt in
        .newPeopleList(titled: title, identifier: identifier, people: people, createdAt: createdAt)
      }
    }
  }

  private func writeList(_ work: () async throws(WriteProblem) -> Void) async throws(WriteProblem) {
    do {
      try await taps.carryOut { () async throws(WriteProblem) in
        guard canWrite else { throw .readOnly }
        try await work()
      }
    } catch {
      // The account was left meanwhile, and the screen that would say it is gone.
      if taps.isClosed { tell(error) }
      throw error
    }
  }
}
