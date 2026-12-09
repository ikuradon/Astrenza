import NostrKit
import Observation
import Sync

/// The app's account state: the entry screen until an account is confirmed, then that account's session. The
/// confirmed account is remembered, so the next launch opens it (discovery from the stored lists, then the home sync).
@MainActor @Observable
final class AppModel {
  enum Screen {
    case entry(EntryModel)
    case account(AccountSession)
  }

  private(set) var screen: Screen
  @ObservationIgnored let backend: any AccountBackend
  @ObservationIgnored private var launched = false

  init(backend: any AccountBackend) {
    self.backend = backend
    // A placeholder until every property is set; `makeEntry` needs `self`.
    screen = .entry(EntryModel(backend: backend) { _ in })
    if let account = backend.currentAccount, let session = try? AccountSession(account: account, backend: backend) {
      screen = .account(session)
    } else {
      screen = .entry(makeEntry())
    }
  }

  /// Starts the remembered account's session (once; the root view calls it when it appears).
  func launch() async {
    guard !launched else { return }
    launched = true
    guard case .account(let session) = screen else { return }
    await session.start()
    await session.startHome()
  }

  /// The entry screen confirmed an account: remember it and start its home sync on the session that discovered it.
  func open(_ session: AccountSession) async {
    backend.currentAccount = session.account
    screen = .account(session)
    await session.startHome()
  }

  /// Stops the account's sync and goes back to the entry screen. Its store stays on the device.
  func useAnotherAccount() async {
    if case .account(let session) = screen { await session.stop() }
    backend.currentAccount = nil
    screen = .entry(makeEntry())
  }

  private func makeEntry() -> EntryModel {
    EntryModel(backend: backend) { [weak self] session in await self?.open(session) }
  }
}
