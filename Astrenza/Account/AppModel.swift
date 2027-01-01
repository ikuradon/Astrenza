import AccountKeys
import Foundation
import NostrKit
import Observation
import Sync

/// The accounts of this device: the tabs of the one shown, or the entry screen while there is none. The one place that
/// starts an account's session or its outbox sender: one opens only once nothing else of it runs (`free`). The changes, a
/// switch, an account added or removed, run one after another.
///
/// So an account has one sync, but for one case: while the app is away and the sync of the account shown is paused, a look
/// for news may ask that account's relays over another (`AlertCheck`). It asks three questions, plans nothing, and hands
/// what it stored to the paused one. No session starts and no account is left or removed before it ended.
@MainActor @Observable
final class AppModel {
  /// What a change could not do; an alert says it once.
  enum Problem: Equatable {
    case notOpened
    case keyNotRemoved
    /// A tap failed after its account was left, with the account's name: nothing else is there to say it.
    case notDone(WriteProblem, account: String)
  }

  /// The account shown, and all its screens' models; nil: the entry screen.
  private(set) var tabs: AccountTabsModel?
  /// The accounts as the switcher and the settings list them.
  private(set) var accounts: [AccountListEntry]
  /// The entry screen is open over the account shown, to add another.
  private(set) var isAdding = false
  /// The account a switch or a removal is about, until it is done: it may wait some seconds for a follow being changed.
  private(set) var changing: PublicKey?
  /// The account the user is asked about, whether to remove it, with what it has not sent.
  var removing: AccountListEntry?
  var problem: Problem?
  @ObservationIgnored let backend: any AccountBackend
  /// What is chosen for the whole app.
  let preferences: AppPreferences
  @ObservationIgnored let pictures = AccountPictures()
  /// What all this takes on the device, and what cleans it: it goes on when its page closes.
  let storage: StorageModel
  let dataUse: DataUseModel
  @ObservationIgnored let alerts: Alerts
  @ObservationIgnored let sheets = OpenSheets()
  @ObservationIgnored let links = OutsideLinks()
  var videos: VideoParts { backend.videos }
  /// One for the app: what an entry drops must be gone before the next one looks the same account up.
  @ObservationIgnored private(set) lazy var entry = EntryModel(
    backend: backend, shownWriter: { [weak self] in self?.tabs?.session.writer },
    openListed: { [weak self] in await self?.openListed($0) }, confirmed: { [weak self] in await self?.open($0) })
  @ObservationIgnored private var launched = false
  /// The first account's session starts, or the entry screen shows: from now on another one may be opened.
  @ObservationIgnored private(set) var isOpen = false
  /// The account tapped last: a switch that finds another one here gives way to it.
  @ObservationIgnored private var wanted: PublicKey?
  @ObservationIgnored private var lastChange: Task<Void, Never>?
  /// The accounts left whose session has not stopped yet, and those whose outbox is being sent.
  @ObservationIgnored var closing: [PublicKey: (signer: RemoteSignerModel, end: Task<Void, Never>)] = [:]
  @ObservationIgnored private var senders: [PublicKey: OutboxSender] = [:]
  /// The accounts whose sender starts again once the app is in front.
  @ObservationIgnored private var sendersDue: Set<PublicKey> = []
  @ObservationIgnored private var refreshes = 0
  /// The accounts not shown that write just now, and the composer that is open for one of them (`OtherAccounts`).
  @ObservationIgnored var guests: [PublicKey: GuestAccount] = [:]
  var guestReply: GuestReply?
  /// Whose composers are closing.
  @ObservationIgnored var repliedGuests: [GuestAccount] = []

  convenience init(backend: any AccountBackend) { self.init(alerts: Alerts(backend: backend)) }

  init(alerts: Alerts) {
    self.alerts = alerts
    backend = alerts.backend
    preferences = AppPreferences(store: backend.preferences)
    AppPreferences.shared = preferences
    storage = StorageModel(backend: backend)
    dataUse = DataUseModel(backend: backend)
    let listed = backend.accounts
    accounts = listed.map { AccountListEntry(account: $0) }
    // One whose store cannot be opened leaves the place to the next.
    for account in [backend.currentAccount].compactMap(\.self) + listed where tabs == nil { tabs = makeTabs(account) }
    storage.app = self
    alerts.app = self
    links.app = self
    sheets.areDone = { [weak self] in self?.openWhatWaits() }
  }

  /// Starts the session of the account the app opens with (once; the root view calls it when it appears), then the
  /// senders of the others: one with nothing to send opens no connection and ends.
  func launch() async {
    guard !launched else { return }
    launched = true
    await alerts.lookEnded()
    tabs?.session.writer.others = self
    isOpen = true
    openWhatWaits()
    if let tabs { await Self.start(tabs.session, launches: true) }
    await change { [self] in
      for account in backend.accounts { send(for: account) }
    }
  }

  // MARK: - Changes

  /// Shows another account of this device, as a launch does.
  func switchTo(_ account: PublicKey) async {
    wanted = account
    await alerts.lookEnded()
    await change { [self] in
      guard wanted == account, tabs?.session.account != account, backend.accounts.contains(account) else { return }
      changing = account
      defer { changing = nil }
      await free(account)
      // Another account was tapped meanwhile.
      guard wanted == account else { return send(for: account) }
      guard let next = makeTabs(account) else {
        problem = .notOpened
        return
      }
      await leaveShown()
      show(next, launches: true)
    }
  }

  /// Opens the entry screen over the account shown, which goes on.
  func add() { isAdding = true }

  /// Does nothing once the account was confirmed: it is being opened.
  func cancelAdding() {
    if !entry.isOpening { closeEntry() }
  }

  private func closeEntry() {
    isAdding = false
    entry.clear()
  }

  /// Takes the account off this device. The one shown makes place for the next on the list, or for the entry screen.
  func remove(_ account: PublicKey) async {
    await alerts.lookEnded()
    await change { [self] in
      guard backend.accounts.contains(account) else { return }
      changing = account
      defer { changing = nil }
      if let tabs, tabs.session.account == account {
        await removeShown(tabs)
      } else {
        await free(account)
        if !takeOff(account) { send(for: account) }
      }
      accounts.removeAll { !backend.accounts.contains($0.account) }
    }
  }

  /// Reads again what the list says of each account.
  func refreshAccounts() async {
    refreshes += 1
    let refresh = refreshes
    var read: [AccountListEntry] = []
    for account in backend.accounts { read.append(await backend.entry(for: account)) }
    // An account may have come or gone meanwhile.
    guard refresh == refreshes, read.map(\.account) == backend.accounts else { return }
    accounts = read
    loadPictures(of: read)
    pictures.drawPlanets(of: read.map(\.account))
  }

  /// Puts the accounts in the order the menu and the settings list them.
  func moveAccounts(from offsets: IndexSet, to offset: Int) {
    var moved = accounts
    moved.move(fromOffsets: offsets, toOffset: offset)
    backend.reorder(moved.map(\.account))
    if backend.accounts == moved.map(\.account) { accounts = moved }
  }

  /// Each through the preview server of its own account, if that has one: never with another account's sign-in.
  private func loadPictures(of entries: [AccountListEntry]) {
    let session = tabs?.session
    for entry in entries {
      guard let picture = entry.picture, pictures.loaded[picture] == nil else { continue }
      let isShown = entry.account == session?.account
      let route =
        isShown
        ? session?.mediaServer.route
        : backend.pictureRoute(for: entry.account, network: session?.pictureNetwork ?? .lowData)
      // Whether the network is mobile data is known once Home's sync runs.
      pictures.load([picture], by: route, mayDownload: (session?.homeStarts ?? 0) > 0)
    }
  }

  // MARK: - The entry screen

  /// It confirmed a new account, whose session runs since the lookup.
  private func open(_ session: AccountSession) async {
    wanted = session.account
    await alerts.lookEnded()
    pictures.added(session.account)
    await change { [self] in
      await leaveShown()
      // From here on what comes is news.
      _ = alerts.books.book(of: session.account, at: alerts.now())
      show(makeTabs(session), launches: false)
      closeEntry()
    }
  }

  /// It named an account of this device.
  private func openListed(_ account: PublicKey) async {
    closeEntry()
    await switchTo(account)
  }

  // MARK: - Opening and leaving

  func change(_ work: @escaping () async -> Void) async {
    let earlier = lastChange
    let change = Task {
      await earlier?.value
      await work()
    }
    lastChange = change
    await change.value
  }

  private func makeTabs(_ account: PublicKey) -> AccountTabsModel? {
    (try? AccountSession(account: account, backend: backend)).map(makeTabs)
  }

  private func makeTabs(_ session: AccountSession) -> AccountTabsModel {
    let made = AccountTabsModel(session: session)
    made.mentions.wasRead = { [alerts] in alerts.read(upTo: $0, in: $1, of: session.account) }
    made.messages.wasSeen = { [alerts] in alerts.readMessages(of: session.account) }
    return made
  }

  private func show(_ next: AccountTabsModel, launches: Bool) {
    let account = next.session.account
    next.session.writer.others = self
    tabs = next
    backend.currentAccount = account
    if !accounts.contains(where: { $0.account == account }) { accounts.append(AccountListEntry(account: account)) }
    // The next change does not wait for it.
    Task { await Self.start(next.session, launches: launches) }
  }

  private static func start(_ session: AccountSession, launches: Bool) async {
    if launches { await session.start(snapshot: true) }
    await session.startHome()
  }

  /// Leaves the account shown. Its place is saved when this returns; the rest goes on behind the next screen, because a
  /// tap being carried out may wait for relays.
  private func leaveShown() async {
    guard let left = tabs else { return }
    let account = left.session.account
    await left.savePlace()
    let end = Task {
      await left.leave()
      if let failed = left.session.writer.untold, problem == nil {
        problem = .notDone(failed, account: (accounts.first { $0.account == account }?.title) ?? "")
      }
      closing[account] = nil
      send(for: account)
    }
    closing[account] = (left.session.writer.remote, end)
  }

  /// Returns once nothing of the account runs: not the session it was left with, not its sender. A remote signer that is
  /// still waited for behind the next screen holds nobody up here: it may never answer.
  func free(_ account: PublicKey) async {
    while true {
      if let closing = closing[account] {
        await closing.signer.close()
        await closing.end.value
      } else if let sender = senders[account] {
        await sender.stop()
        ended(sender, for: account)
      } else {
        return
      }
    }
  }

  /// Sends what an account not shown has written. Only from a change or at the end of leaving one: elsewhere it could
  /// come between `free` and the session that waited for it.
  func send(for account: PublicKey) {
    guard tabs?.session.account != account, closing[account] == nil, senders[account] == nil,
      backend.accounts.contains(account), let sender = try? OutboxSender(account: account, backend: backend)
    else { return }
    senders[account] = sender
    Task {
      await sender.run()
      // One stopped before it ran returns at once, its sync still stopping.
      await sender.stop()
      ended(sender, for: account)
    }
  }

  private func ended(_ sender: OutboxSender, for account: PublicKey) {
    if senders[account] === sender { senders[account] = nil }
  }

  // MARK: - Removing

  private func removeShown(_ removed: AccountTabsModel) async {
    let account = removed.session.account
    let listed = backend.accounts
    let index = listed.firstIndex(of: account) ?? 0
    var next = Array(listed[(index + 1)...] + listed[..<index])
    // First of all: it may wait for relays, and the screens of an account without a store would lose what is typed.
    let waiting = next.first
    if let waiting { await free(waiting) }
    // For a Keychain that refuses. What a tap is still carrying out goes with the account.
    await removed.savePlace()
    await removed.messages.close(isLeft: true)
    await removed.session.stop()
    // Before the account goes: a crash in between must not open it again.
    backend.currentAccount = next.first
    let isRemoved = takeOff(account)
    if !isRemoved { next.insert(account, at: 0) }
    for candidate in next {
      await free(candidate)
      guard let opened = makeTabs(candidate) else { continue }
      show(opened, launches: true)
      if let waiting { send(for: waiting) }
      return
    }
    tabs = nil
    // It names the relays of the accounts that were here.
    await dataUse.reset()
  }

  /// False when the Keychain refused: then the account stays, though its wallet may be disconnected already.
  private func takeOff(_ account: PublicKey) -> Bool {
    do {
      try backend.removeAccount(account)
      backend.draftKeepers.forget(account)
      alerts.removed(account)
      return true
    } catch {
      problem = .keyNotRemoved
      return false
    }
  }
}

extension AppModel {
  /// What iOS handed the app while it could show nothing: a notification that was tapped, a link of another app.
  private func openWhatWaits() {
    alerts.openTapped()
    links.openWaiting()
  }

  /// Asks before removing the account, with what would be lost now.
  func askToRemove(_ account: PublicKey) async { removing = await backend.entry(for: account) }
}

// MARK: - Sending after a look for news

extension AppModel {
  /// After a look for news, from the change it ran in. While the app is away nothing is sent, but a sender would have the
  /// account's remote signer encrypt what is not yet: another device would light up at every look.
  func sendInFront(for account: PublicKey) {
    if alerts.isInFront() { send(for: account) } else { sendersDue.insert(account) }
  }

  /// The app is in front again.
  func sendWhatIsDue() async {
    guard !sendersDue.isEmpty else { return }
    await change { [self] in
      for account in sendersDue { send(for: account) }
      sendersDue = []
    }
  }
}
