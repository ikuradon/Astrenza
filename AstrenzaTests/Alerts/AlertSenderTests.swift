import NostrKit
import NostrTestSupport
import RelayPool
import Testing

@testable import Astrenza

/// A look for news stops an account's outbox. Before it goes on, a remote signer may have to encrypt what waits there.
@MainActor @Suite(.hangCap)
struct AlertSenderTests {
  @Test func theOutboxGoesOnOnlyOnceTheAppIsInFront() async {
    let other = FixtureData.writerKey.publicKey
    let backend = AccountsBackend(author: TestSigner(label: "alerts-sender").publicKey)
    backend.base.accounts = [FixtureData.key(201), other]
    backend.currentAccount = FixtureData.key(201)
    let isInFront = Recorded(true)
    let alerts = Alerts(backend: backend, center: FakeAlertCenter(), isInFront: { isInFront.value })
    let app = AppModel(alerts: alerts)
    await app.launch()
    await alerts.choose(.wake)
    await eventually { backend.events[other] == [.made, .sends] }

    isInFront.value = false
    let isOver = Recorded(false)
    let look = Task {
      await alerts.look()
      isOver.value = true
    }
    await eventually {
      backend.base.send(NetworkPathStatus(available: false))
      return isOver.value
    }
    await look.value
    #expect(backend.events[other] == [.made, .sends, .stopped])
    isInFront.value = true
    await alerts.appCame()
    await eventually { backend.events[other] == [.made, .sends, .stopped, .made, .sends] }
    await app.tabs?.session.stop()
  }
}
