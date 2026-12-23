#if DEBUG
  import NostrKit
  import RelayPool
  import Sync

  /// Knows one address, the fixture account's.
  struct FixtureNIP05: NIP05Resolving {
    func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
      guard "\(address)" == FixtureAccountBackend.address else { throw .nameNotFound }
      return NIP05Resolution(address: address, publicKey: FixtureData.account, relays: [])
    }
  }

  struct FixtureLifecycle: ApplicationLifecycleSource {
    func subscribe() -> LifecycleSubscription {
      LifecycleSubscription(
        changes: AsyncStream { _ in }, snapshot: { LifecycleSnapshot(isForeground: true, after: 0) })
    }
  }
#endif
