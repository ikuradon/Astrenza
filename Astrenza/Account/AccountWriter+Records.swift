import Compose
import NostrCrypto
import NostrKit
import StoreCore
import Sync
import SyncCore

/// What the account says of itself (docs/spec.md, "Profile and relays"): its profile, its relay list and its pinned posts,
/// each changed on top of the newest one, like its follow list.
extension AccountWriter {
  /// Opens the profile's editor, or says why the account cannot write.
  func editProfile() {
    guard canWrite else {
      problem = .readOnly
      return
    }
    isEditingProfile = true
  }

  /// The one this device holds, which is what an editor shows first.
  func stored(_ record: AccountRecord) async -> Event? {
    let filter = Filter(authors: [account], kinds: [record.rawValue], limit: 1)
    return await read { try $0.events(matching: filter).first }
  }

  /// The newest one, asked from the relays now; nil when there is none. Never the one this device holds alone: it is
  /// replaced as a whole, and an old one would take back everything changed since with another app.
  func newest(_ record: AccountRecord) async throws(WriteProblem) -> Event? {
    guard let sync else { throw .notReady }
    switch await sync.newest(record) {
    case .newest(let newest): return newest
    case .none: return nil
    case .unknown(let silent): throw .newestUnknown(record, silent: silent)
    }
  }

  /// Writes the fields that differ from what the editor began with.
  func saveProfile(_ edited: ProfileFields, from shown: ProfileFields) async throws(WriteProblem) {
    try await save(.profile) { newest, createdAt throws(ComposeRefusal) in
      try .profile(newest, edited: edited, from: shown, createdAt: createdAt)
    }
  }

  /// Writes the relays that differ from what the editor began with, as one change. The profile and the follow list are
  /// asked for at the same time, from the relays that are left: the sync hands what it knows of them to the new ones.
  func saveRelays(_ edited: [RelayListEntry], from shown: [RelayListEntry]) async throws(WriteProblem) {
    try await save(.relays, asking: [.profile, .follows]) { newest, createdAt throws(ComposeRefusal) in
      try .relayList(newest, edited: edited, from: shown, createdAt: createdAt)
    }
  }

  /// Writes the relays for messages that differ from what the editor began with.
  func saveMessageRelays(_ edited: [RelayListEntry], from shown: [RelayListEntry]) async throws(WriteProblem) {
    try await save(.messageRelays) { newest, createdAt throws(ComposeRefusal) in
      try .messageRelayList(newest, edited: edited, from: shown, createdAt: createdAt)
    }
  }

  /// Pins a post to the account's profile, whoever wrote it, or no longer.
  func setPinned(_ post: EventID, by author: PublicKey, _ isPinned: Bool) async {
    guard canWrite else { return tell(.readOnly) }
    // Two changes made from the same list would take one of them back.
    guard changingPin == nil else {
      if changingPin != post { tell(.notReady) }
      return
    }
    changingPin = post
    defer { changingPin = nil }
    do {
      try await taps.carryOut { () async throws(WriteProblem) in
        let list = try await newest(.pins)
        if let list { activity.apply([list]) }
        let hint = isPinned ? await relayHint(for: author) : nil
        try await publish(
          willSend: { writtenPins = $0 },
          { createdAt in .pinList(list, pinning: post, by: author, isPinned, seenOn: hint, createdAt: createdAt) })
      }
    } catch {
      tell(error)
    }
  }

  /// No relay took the last change of the pinned posts.
  var hasUnsentPins: Bool { unsent.values.contains { $0.kind == AccountRecord.pins.rawValue } }

  /// `asking`: records whose newest one this device should know before the change. Nobody's silence about them stops it.
  private func save(
    _ record: AccountRecord, asking further: [AccountRecord] = [],
    _ change: (Event?, Int64) throws(ComposeRefusal) -> EventDraft?
  ) async throws(WriteProblem) {
    do {
      try await taps.carryOut { () async throws(WriteProblem) in
        guard canWrite else { throw .readOnly }
        async let others: Void = Self.ask(sync, for: further)
        let newest = try await newest(record)
        await others
        try await publish(
          willSend: { if record == .profile { writtenProfile = $0 } },
          { createdAt throws(ComposeRefusal) in try change(newest, createdAt) })
      }
    } catch {
      // The account was left meanwhile, and the screen that would say it is gone.
      if taps.isClosed { tell(error) }
      throw error
    }
  }

  /// The sync keeps what the relays answer.
  private nonisolated static func ask(_ sync: (any AccountSync)?, for records: [AccountRecord]) async {
    guard let sync else { return }
    await withTaskGroup { group in
      for record in records { group.addTask { _ = await sync.newest(record) } }
    }
  }
}
