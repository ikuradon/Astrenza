import AlertCore
import Foundation
import HomeTimeline
import NostrKit
import PushCore
import PushStore
import TimelineSources
import UIKit

/// What the app and its notification extension leave each other (docs/spec.md, "Push servers"; decision 0020, "Told
/// once"). Nothing of a push becomes a post here: the app fetches and checks every event itself.
extension Alerts {
  // MARK: Told once

  /// What a push showed since the last look is told, and the rest is still news.
  func withoutPushed(_ news: [Alert], to account: PublicKey) -> [Alert] {
    let pushed = learnPushed(to: account)
    return pushed.isEmpty ? news : news.filter { !pushed.contains($0.event) }
  }

  @discardableResult
  private func learnPushed(to account: PublicKey) -> Set<EventID> {
    guard let folder = push.parts.folder else { return [] }
    let pushed = folder.told().unhidden(folder.pushed().shown).filter { $0.account == account }
    guard !pushed.isEmpty else { return [] }
    books.change(account, at: now()) { $0.announce(pushed, at: now()) }
    return Set(pushed.map(\.event))
  }

  /// A push that brings the same later makes no sound. One that came before only said that something came, as it did not
  /// know whether they are muted (`PushCard.Words.unsure`), and goes now. `id`: of the notification that says more.
  func noteTold(_ alerts: [Alert], to account: PublicKey, by id: String) async {
    guard let folder = push.parts.folder, pushedAccounts?.contains(account) == true else { return }
    folder.note(
      told: alerts.map { AlertLog.Entry(account: account, event: $0.event, date: $0.at, shownAt: now()) })
    let events = Set(alerts.map(\.event))
    await clear { $0.id != id && $0.target.account == account && $0.event.map(events.contains) == true }
  }

  /// One came while the app was in front, where the extension reads it all the same and nobody sees it. One without an
  /// event is about the registration itself, and one without a link may have a code quicker than the server's answer.
  func pushCame(_ link: AlertLink?) {
    push.takeCodes()
    guard let link else { return }
    guard let event = link.event else {
      Task { await keepUpPushes(mends: true) }
      return
    }
    push.parts.folder?.note(
      hidden: AlertLog.Entry(account: link.account, event: event, date: link.date, shownAt: now()))
  }

  // MARK: Keeping it up

  /// What is due at the push servers, without anybody's signature (`PushServers.keepUp`).
  func keepUpPushes(mends: Bool = false) async {
    guard push.build != nil else { return }
    // Another way was chosen, and the app ended before that was done. Nil says nothing: it may not be readable yet.
    if let storedWay, storedWay != .push { push.leaveAll() }
    guard !push.open().isEmpty else { return }
    // Whose new posts an account wants to hear of.
    readChoices()
    await push.keepUp(mends: mends)
  }

  /// The same once the app was left: new lists and people are known to the servers before something comes from them.
  func keepUpPushesAway() async {
    guard !push.open().isEmpty else { return }
    let upkeep = Task { await keepUpPushes() }
    let time = UIApplication.shared.beginBackgroundTask(withName: "Push servers") { upkeep.cancel() }
    await upkeep.value
    UIApplication.shared.endBackgroundTask(time)
  }

  /// Another way was chosen. What pushes told of until now stays told.
  func leavePushes() {
    clearFolder()
    push.leaveAll()
    Task { await push.endLeft() }
  }

  private func clearFolder() {
    for account in backend.accounts { learnPushed(to: account) }
    push.parts.folder?.clear()
  }

  // MARK: Names

  /// The accounts a push server may know; nil while that cannot be read.
  private var pushedAccounts: Set<PublicKey>? {
    push.open()
    return push.records.map { Set($0.values.flatMap(\.registrations.keys)).intersection(backend.accounts) }
  }

  /// The app was left: from now on the extension says who somebody is, and opens no store for it.
  func leaveNames() async {
    guard let folder = push.parts.folder, let accounts = pushedAccounts else { return }
    guard !accounts.isEmpty else { return clearFolder() }
    let time = UIApplication.shared.beginBackgroundTask(withName: "Names for notifications")
    defer { UIApplication.shared.endBackgroundTask(time) }
    let before = folder.names()
    var names: [PublicKey: PushNames.Account] = [:]
    let limit = PushNames.limit(for: accounts.count)
    for account in accounts {
      names[account] = await self.names(for: account, limit: limit, before: before.accounts[account])
    }
    var new = PushNames(names)
    // One may have been removed meanwhile.
    new.keepOnly(backend.accounts)
    if new != before { folder.save(new) }
  }

  private func names(
    for account: PublicKey, limit: Int, before: PushNames.Account?
  ) async -> PushNames.Account? {
    guard let store = try? backend.timelineStore(for: account) else { return before }
    let petnames = await backend.petnames(of: account)
    let chosen = books.book(of: account, at: now())?.choices.people ?? []
    let feed = MentionsFeed(store: store, account: account)
    guard var people = try? await feed.peopleToName(chosen: chosen, petnames: petnames, limit: limit) else {
      return before
    }
    let mutes = await AlertCheck(backend: backend, app: { [weak self] in self?.app }, now: now).muteModel(of: account)
    var muted = mutes.rules.peopleEnds
    var privately = Set(mutes.privateItems.filter { $0.kind == .person }.compactMap { PublicKey(hex: $0.value) })
    privately.remove(account)
    // A locked iPhone does not give out whom the account muted privately, and a signer may not have said it yet. It was
    // known before, and no push may name just them. A pause is known here in any case.
    let lacksSome = mutes.lacksPrivatePart && before?.isCut == true
    if mutes.lacksPrivatePart, let before {
      let known = before.privately.all
      privately.formUnion(known)
      for person in known where !mutes.isPaused(MuteItem(kind: .person, value: person.hex)) {
        muted[person] = .max
      }
      // Some had no room then, and who of them has a name only now is not known.
      if lacksSome { people.removeAll { before.names[$0.person] == nil } }
    }
    return PushNames.Account(
      owner: await owner(of: account), people: people.map { ($0.person, $0.name) }, muted: muted,
      privately: privately, isCut: lacksSome, limit: limit)
  }

  /// The account left this device. What the extension noted of it goes with the whole file, so the others learn first
  /// what was told of them.
  func forgetPushes(to account: PublicKey) {
    guard let folder = push.parts.folder else { return }
    let others = backend.accounts.filter { $0 != account }
    for other in others { learnPushed(to: other) }
    folder.keepOnly(others)
  }
}
