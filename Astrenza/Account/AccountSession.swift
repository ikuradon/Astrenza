import NostrKit
import Observation
import RelayPool
import Sync

/// One account's sync while the app shows it: discovery first, then the home sync once it is asked for. It follows
/// the app's lifecycle and the network path, and sets mobile data mode from the path and the setting (R7).
@MainActor @Observable
final class AccountSession {
  let account: PublicKey
  private(set) var settings: SyncSettings
  private(set) var state = SyncState()
  @ObservationIgnored private let backend: any AccountBackend
  @ObservationIgnored private var sync: any AccountSync
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored private var lastPath: NetworkPathStatus?
  @ObservationIgnored private var wantsHome = false
  @ObservationIgnored private var homeStarted = false
  @ObservationIgnored private(set) var stopped = false

  init(account: PublicKey, backend: any AccountBackend) throws {
    self.account = account
    self.backend = backend
    let settings = backend.settings(for: account)
    self.settings = settings
    sync = try backend.makeSync(account: account, settings: settings)
  }

  /// Follows the sync's states, the lifecycle and the network path, then runs discovery.
  func start() async {
    let sync = sync
    let states = await sync.states()
    tasks.append(
      Task { [weak self] in
        for await state in states { await self?.apply(state, from: sync) }
      })
    tasks.append(await sync.follow(lifecycle: backend.lifecycle))
    let paths = backend.networkPaths()
    tasks.append(
      Task { [weak self] in
        for await path in paths { await self?.apply(path, to: sync) }
      })
    await sync.discover()
  }

  /// Starts the home sync once discovery has finished (at once when it already has).
  func startHome() async {
    wantsHome = true
    await startHomeIfReady()
  }

  /// Pull to refresh.
  func resume() async {
    await sync.resume()
  }

  func stop() async {
    guard !stopped else { return }
    stopped = true
    for task in tasks { task.cancel() }
    tasks = []
    await sync.stop()
  }

  /// Saves the settings. A changed mobile data mode applies at once; any other change restarts the sync with them
  /// (discovery again, from the stored lists, then the home sync if it ran).
  func apply(_ new: SyncSettings) async throws {
    try backend.save(new, for: account)
    var sameMode = new
    sameMode.mobileDataMode = settings.mobileDataMode
    let restart = sameMode != settings
    settings = new
    if restart {
      await restartSync()
    } else if let lastPath, lastPath.available {
      await sync.setMobileData(mobileData(for: lastPath))
    }
  }

  func mobileData(for path: NetworkPathStatus) -> Bool {
    settings.mobileData(constrained: path.isConstrained, expensive: path.isExpensive)
  }

  private func restartSync() async {
    guard !stopped else { return }
    for task in tasks { task.cancel() }
    tasks = []
    await sync.stop()
    guard let replacement = try? backend.makeSync(account: account, settings: settings) else { return }
    sync = replacement
    homeStarted = false
    state = SyncState()
    await start()
    await startHomeIfReady()
  }

  private func apply(_ state: SyncState, from source: any AccountSync) async {
    guard source === sync, !stopped else { return }
    self.state = state
    await startHomeIfReady()
  }

  /// Mobile data mode is set before the path, so a path that comes back on a metered link never plans with the normal
  /// budget first. An unavailable path says nothing about the link, so the last decision stays (R7).
  private func apply(_ path: NetworkPathStatus, to target: any AccountSync) async {
    guard target === sync, !stopped else { return }
    lastPath = path
    if path.available { await target.setMobileData(mobileData(for: path)) }
    guard target === sync, !stopped else { return }
    await target.setNetworkPath(path)
  }

  private func startHomeIfReady() async {
    guard wantsHome, !homeStarted, !stopped, state.discovery.phase == .finished else { return }
    homeStarted = true
    await sync.startHome()
  }
}
