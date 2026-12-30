#if DEBUG
  import Foundation
  import NostrKit
  import RelayCore
  import Store
  import StoreCore
  import Sync
  import SyncCore

  // Direct messages (`FixtureMessages`): a relay takes each wrap after a second, and the friend answers a while later.
  extension FixtureSync {
    func lookUpMessageRelays(of people: [PublicKey]) -> [PublicKey: [RelayURL]] {
      guard let messages else { return [:] }
      let relays = Array(FixtureData.relays.prefix(1))
      return Dictionary(uniqueKeysWithValues: people.map { ($0, messages.takesMessages($0) ? relays : []) })
    }

    func publish(wrap: Event) throws {
      guard let messages else { throw PublishError.stopped }
      guard let verified = VerifiedEvent(verifying: wrap) else { throw PublishError.notVerified }
      let entry = OutboxEntry(
        event: wrap, createdAt: wrap.createdAt, relays: [OutboxRelay(relay: FixtureData.relays[0])], isPlanned: true,
        account: account)
      _ = try messages.store.insert(verified, outbox: entry, dropping: [])
      state.outbox[wrap.id] = OutboxItem(entry)
      publish()
      for subscriber in storedSubscribers { subscriber.yield([wrap]) }
      Task { await take(wrap, messages) }
    }

    private func take(_ wrap: Event, _ messages: FixtureMessages) async {
      try? await Task.sleep(for: .seconds(1))
      try? messages.store.removeOutbox(wrap.id)
      state.outbox[wrap.id] = nil
      publish()
      guard MessageRoutes.receiver(of: wrap) == messages.friend.publicKey else { return }
      await friendWrites("A synthetic answer.", after: .seconds(8))
    }

    func friendWrites(_ text: String, after pause: Duration) async {
      try? await Task.sleep(for: pause)
      guard !Task.isCancelled, let new = try? messages?.fromFriend(text) else { return }
      for subscriber in storedSubscribers { subscriber.yield(new) }
    }
  }
#endif
