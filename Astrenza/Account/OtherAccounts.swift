import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SwiftUI
import Sync
import TimelineSources
import UIKit

/// What a long press on a button does with a post from another account of this device than the one shown (docs/spec.md,
/// W10). It only adds: what the other account did already is not taken back here, where nothing shows it.
enum OtherAccountTap: Hashable {
  case reply(to: EventID)
  case repost(EventID)
  case react(to: EventID)

  var post: EventID {
    switch self {
    case .reply(let post), .repost(let post), .react(let post): post
    }
  }
}

@MainActor
protocol OtherAccounts: AnyObject {
  /// Those that can sign, in the order of the list.
  var signingAccounts: [AccountListEntry] { get }
  /// The pictures of the list.
  var pictures: AccountPictures { get }
  /// `shown`: the writer of the account shown, whose store has the post.
  func carryOut(_ tap: OtherAccountTap, as account: PublicKey, for shown: AccountWriter)
  /// The writer of `account`, for a draft of `home` at `place`; nil: it cannot be opened, or cannot sign.
  func borrow(_ account: PublicKey, for place: DraftPlace, of home: AccountWriter) async -> BorrowedWriter?
}

extension OtherAccounts {
  func signingAccounts(besides account: PublicKey) -> [AccountListEntry] {
    signingAccounts.filter { $0.account != account }
  }
}

/// What a composer posts with from another account than the one it was opened for, until it gives it back.
struct BorrowedWriter {
  let writer: AccountWriter
  /// Nil: the account shown, which is there anyway.
  fileprivate(set) var guest: GuestAccount?

  @MainActor func giveBack() { guest?.end() }
}

/// A post of the account shown as another one of this device answers it: that one's store may never have seen it.
struct LentPost {
  let event: Event
  let post: HomePost?
  /// A relay the author's posts are found on.
  let hint: RelayURL?
}

/// An account that is not shown, while it writes: a writer and a sync of its own, with its own key or signer. Nothing
/// is read for it but what a reply asks for.
@MainActor
final class GuestAccount {
  let writer: AccountWriter
  private let sync: any AccountSync
  private let settings: SyncSettings
  private var uses = 0
  /// Called at the moment the last use ended: the next tap gets another guest.
  private let idle: () -> Void
  private var waiting: CheckedContinuation<Void, Never>?
  private var tasks: [Task<Void, Never>] = []
  private var lastTap: Task<Void, Never>?

  /// Nothing else of the account may run (`AppModel.free`).
  init(account: PublicKey, backend: any AccountBackend, idle: @escaping () -> Void) async throws {
    guard backend.accounts.contains(account) else { throw AccountNotListed() }
    settings = backend.settings(for: account)
    sync = try backend.makeSync(account: account, settings: settings)
    self.idle = idle
    let activity = OwnActivityModel(account: account)
    // Before the first tap: a post the account has reacted to is not reacted to again.
    await activity.follow(store: try backend.timelineStore(for: account), events: AsyncStream { $0.finish() })
    writer = AccountWriter(account: account, activity: activity, backend: backend)
    await writer.petnames.load()
    await writer.attach(sync, opensWallet: false)
    tasks.append(await sync.follow(lifecycle: backend.lifecycle))
    let paths = backend.networkPaths()
    tasks.append(Task { [weak self] in for await path in paths { await self?.apply(path) } })
  }

  private func apply(_ path: NetworkPathStatus) async {
    if path.available {
      await sync.networkChanged(
        isMobileData: settings.mobileData(constrained: path.isConstrained, expensive: path.isExpensive))
    }
    await sync.setNetworkPath(path)
  }

  func begin() { uses += 1 }

  /// One tap after another: while one on a post is carried out, the writer drops the next one on it.
  func carryOut(_ tap: @escaping (AccountWriter) async -> Void) {
    begin()
    lastTap = Task { [earlier = lastTap] in
      await earlier?.value
      await tap(writer)
      end()
    }
  }

  func end() {
    uses -= 1
    guard uses == 0 else { return }
    idle()
    waiting?.resume()
    waiting = nil
  }

  /// Returns once the last use ended and what it wrote is stored: nothing of the account runs any more.
  func close() async {
    if uses > 0 { await withCheckedContinuation { waiting = $0 } }
    await writer.finishTaps()
    await sync.stop()
    for task in tasks { task.cancel() }
  }
}

/// The composer for a reply from another account.
struct GuestReply: Identifiable {
  let guest: GuestAccount
  let place: DraftPlace
  var id: ObjectIdentifier { ObjectIdentifier(guest) }
}

extension AppModel: OtherAccounts {
  var signingAccounts: [AccountListEntry] { accounts.filter(\.canWrite) }

  func carryOut(_ tap: OtherAccountTap, as account: PublicKey, for shown: AccountWriter) {
    Task {
      guard let lent = await shown.lend(tap.post) else { return shown.tell(.postGone) }
      await change { [self] in
        guard let guest = await guest(account) else {
          if tabs?.session.account != account { problem = .notOpened }
          return
        }
        guest.writer.lent[tap.post] = lent
        if case .reply(let post) = tap, guest.writer.canWrite {
          guest.begin()
          await guest.writer.keep(lent.event)
          guestReply = GuestReply(guest: guest, place: .reply(to: post))
        } else {
          // The next change of accounts does not wait for a signer.
          guest.carryOut { await Self.carryOut(tap, by: $0) }
        }
      }
    }
  }

  func borrow(_ account: PublicKey, for place: DraftPlace, of home: AccountWriter) async -> BorrowedWriter? {
    // It is answered or quoted from an account whose store may never have seen it.
    let lent: LentPost? = if let post = place.post { await home.lend(post) } else { nil }
    var borrowed: BorrowedWriter?
    await change { [self] in
      if let shown = tabs?.session.writer, shown.account == account {
        borrowed = BorrowedWriter(writer: shown)
      } else if let guest = await guest(account) {
        guest.begin()
        borrowed = BorrowedWriter(writer: guest.writer, guest: guest)
      }
    }
    guard let borrowed else { return nil }
    guard borrowed.writer.canWrite else {
      borrowed.giveBack()
      return nil
    }
    if let lent {
      borrowed.writer.lent[lent.event.id] = lent
      await borrowed.writer.keep(lent.event)
    }
    return borrowed
  }

  private static func carryOut(_ tap: OtherAccountTap, by writer: AccountWriter) async {
    switch tap {
    case .reply: writer.tell(.readOnly)
    case .repost(let post): await writer.repost(post)
    case .react(let post): if !writer.activity.isReacted(post) { await writer.toggleReaction(to: post) }
    }
    // No button of the account shown says that it was done.
    if writer.untold == nil, AppPreferences.shared.haptics != .none {
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
  }

  /// The composer is on its way out.
  func guestReplyCloses() {
    if let guestReply { repliedGuests.append(guestReply.guest) }
    guestReply = nil
  }

  /// It is gone: what it wrote is sent, and what it did not is the account's draft. Not before: it keeps the last of the
  /// draft as it goes, and an alert that this failed needs the screen for itself.
  func guestReplyClosed() {
    for guest in repliedGuests { guest.end() }
    repliedGuests = []
  }

  /// The one that is there already, or a new one; nil when the account cannot be opened, or is the one shown.
  private func guest(_ account: PublicKey) async -> GuestAccount? {
    if let guest = guests[account] { return guest }
    await free(account)
    guard tabs?.session.account != account else { return nil }
    guard
      let guest = try? await GuestAccount(
        account: account, backend: backend, idle: { [weak self] in self?.guests[account] = nil })
    else { return nil }
    guest.writer.others = self
    guests[account] = guest
    let end = Task {
      await guest.close()
      if let failed = guest.writer.untold, problem == nil {
        problem = .notDone(failed, account: accounts.first { $0.account == account }?.title ?? "")
      }
      closing[account] = nil
      send(for: account)
    }
    closing[account] = (guest.writer.remote, end)
    return guest
  }
}

extension AccountWriter {
  /// The post for a tap from another account; nil once it is not stored any more.
  fileprivate func lend(_ id: EventID) async -> LentPost? {
    guard let event = try? await stored(id) else { return nil }
    let post = await read { try ComposerModel.post(id, in: $0) }
    return LentPost(event: event, post: post, hint: await relayHint(for: event.pubkey))
  }

  /// Stores a post of the account shown for this one too: what answers it may stay a draft, and be opened long after.
  fileprivate func keep(_ event: Event) async {
    guard let store = try? backend.timelineStore(for: account) else { return }
    await Task.detached {
      guard let verified = VerifiedEvent(verifying: event) else { return }
      var store = store
      _ = try? store.insert([verified], from: nil)
    }.value
  }

  /// A relay the author's posts are found on, for a tag that names one.
  func relayHint(for author: PublicKey) async -> RelayURL? {
    if let hint = await sync?.relayHint(for: author) { return hint }
    return lent.values.first { $0.event.pubkey == author }?.hint
  }
}

extension View {
  /// The composer of a reply from another account, over the tabs.
  func presentsGuestReply(of app: AppModel) -> some View {
    sheet(
      item: Binding(get: { app.guestReply }, set: { if $0 == nil { app.guestReplyCloses() } }),
      onDismiss: app.guestReplyClosed
    ) { reply in
      ComposerView(writer: reply.guest.writer, place: reply.place, isGuest: true)
    }
  }
}
