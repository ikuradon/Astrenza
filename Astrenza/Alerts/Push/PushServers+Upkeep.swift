import AlertCore
import Foundation
import NostrKit
import PushCore
import PushStore

/// What goes on by itself with what is registered, and how it ends (docs/spec.md, "Push servers"). All of it goes with
/// the registration's own token or the handle's own secret. Nothing here asks an account to sign: with a remote signer
/// that would light up another device of its user, at any hour.
extension PushServers {
  /// Ends what is left to be ended, and sends what is due. `mends`: the app is in front, where the bridge's silent push
  /// arrives.
  func keepUp(mends: Bool = false) async {
    await withDiscardingTaskGroup { group in
      for server in open().keys { group.addTask { await self.keepUp(at: server) } }
    }
    guard mends, records?.values.contains(where: { $0.registrations.values.contains { $0.id != nil } }) == true else {
      return
    }
    // iOS answers by the app delegate (`deviceCame`), which goes on from there.
    if device == nil { parts.askDevice() } else { await mend() }
  }

  /// One at a time for each server. Who comes meanwhile is served by another round.
  func keepUp(at server: PushOrigin) async {
    guard upkeeps.insert(server).inserted else {
      owed.insert(server)
      return
    }
    defer { upkeeps.remove(server) }
    repeat {
      owed.remove(server)
      // Switched off while this server was being told of it.
      for account in accounts(at: server) where choices(account)?.isOn == false {
        silence(Place(server: server, account: account))
      }
      await endLeft(at: server)
      for account in accounts(at: server) { await keepUp(Place(server: server, account: account)) }
    } while owed.contains(server)
  }

  private func keepUp(_ place: Place) async {
    guard let registered = registration(at: place), !registered.hasStopped, !isWorking(at: place) else { return }
    let lists = await PushLists.newest(of: place.account, in: backend)
    let due = registered.upkeep(lists: lists, people: choices(place.account)?.people, at: now())
    guard !due.isEmpty, let document = await known(place.server) else { return }
    for one in due {
      guard let sent = registration(at: place), !sent.hasStopped, !isWorking(at: place),
        let request = document.request(one, for: sent), let answer = await parts.ask(request)
      else { return }
      // It may have been changed or ended meanwhile: then it is due again.
      guard registration(at: place) == sent, let new = sent.after(one, answer, at: now()) else { continue }
      guard keep(.registration(new, place.account), at: place.server) else { return }
    }
  }

  /// What the server says of itself, read once while the app runs, and then once a day (`mend`).
  private func known(_ server: PushOrigin) async -> PushServerDocument? {
    if let document = document(of: server) { return document }
    return await read(server)
  }

  // MARK: The way to this phone

  /// Looks after the way from the servers to this phone, one registration after another: once a day, and whenever Apple
  /// names it otherwise or a server gave up on it. What does not go well is tried again after an hour.
  func mend() async {
    guard let build, let device, !isMending else { return }
    isMending = true
    defer { isMending = false }
    for (server, record) in open().sorted(by: { $0.key < $1.key }) {
      for account in record.registrations.keys.sorted() {
        let place = Place(server: server, account: account)
        func isDue() -> Bool {
          records?[server]?.needsMending(for: account, device: device, at: now()) == true
        }
        // What the user does goes first, and what stopped there stays on the page.
        guard !isAnythingRunning else { return }
        guard isDue(), runs[place] == nil, mendedAt[place].map({ now() - $0 >= 3_600 }) ?? true else { continue }
        mendedAt[place] = now()
        // Its key may be another one since.
        guard let document = await read(server), isDue(), let record = records?[server] else { continue }
        guard !isAnythingRunning, runs[place] == nil else { return }
        if document.name != record.name { _ = keep(.name(document.name), at: server) }
        let order = PushRun.Order(mending: account, at: document, build: build)
        runs[place] = Run(machine: PushRun(order, record), isQuiet: true)
        // Its end calls for the next one.
        return step(place, .begin)
      }
    }
  }

  private var isAnythingRunning: Bool { runs.values.contains { $0.step != nil } }

  // MARK: The end

  /// Has the server forget the account, and the bridge the handle when nobody of this phone is left there. Nobody signs
  /// for it, and what does not answer is asked again at each launch.
  func turnOff(_ place: Place) async {
    leave(place)
    await endLeft(at: place.server)
  }

  /// The account leaves this phone: nothing here names it from now on.
  func leave(_ account: PublicKey) {
    for server in open().keys { leave(Place(server: server, account: account)) }
    forgetFound(for: account)
  }

  /// Another way was chosen: no server is to send anything any more.
  func leaveAll() {
    for server in open().keys {
      for account in accounts(at: server) { leave(Place(server: server, account: account)) }
    }
  }

  /// The account is to be told of nothing: that counts at once for its servers too, and nobody signs for it.
  func silence(_ account: PublicKey) {
    for server in open().keys { silence(Place(server: server, account: account)) }
    Task { await endLeft() }
  }

  private func silence(_ place: Place) {
    // Only its answer brings what a new registration is ended with. It is, as soon as that came (`keepUp`).
    guard registration(at: place) != nil || runs[place]?.step != .registration else { return }
    leave(place)
  }

  private func leave(_ place: Place) {
    forgetDraft(at: place)
    forget(place)
    guard open()[place.server]?.registrations[place.account] != nil else { return }
    _ = keep(.registration(nil, place.account), at: place.server)
    // It stays in the list, also where only its address was typed once.
    _ = add(place.server.name, for: place.account)
  }

  /// Everything that is left to be ended, at all servers.
  func endLeft() async {
    await withDiscardingTaskGroup { group in
      for server in open().keys { group.addTask { await self.endLeft(at: server) } }
    }
  }

  private func endLeft(at server: PushOrigin) async {
    for one in open()[server]?.leaving ?? [] where ending.insert(one).inserted {
      defer { ending.remove(one) }
      if await isEnded(one, at: server) { _ = keep(.left(one), at: server) }
    }
    await handBack(to: server)
  }

  private func isEnded(_ one: PushLeaving, at server: PushOrigin) async -> Bool {
    if one.isOver(at: now()) { return true }
    guard let request = await known(server)?.end(one) else { return false }
    return await parts.ask(request)?.isEnded == true
  }

  /// Nobody of this phone is at the server any more: the bridge hands nothing on from there, also while the server itself
  /// does not answer. Once both know, the keys go.
  private func handBack(to server: PushOrigin) async {
    func isUnused() -> Bool {
      records?[server]?.registrations.isEmpty == true && !runs.keys.contains { $0.server == server }
    }
    guard isUnused(), let record = records?[server], handingBack.insert(server).inserted else { return }
    defer { handingBack.remove(server) }
    if let handle = record.handle, let request = PushRequest.giveUp(handle) {
      let answer = await parts.ask(request)
      // Somebody may have begun anew there, who has to ask for another handle.
      guard records?[server]?.handle == handle else { return }
      if answer?.isHandedBack == true || handle.isOver(at: now()) { _ = keep(.handle(nil), at: server) }
    }
    guard isUnused(), let record = records?[server], record.handle == nil, record.leaving.isEmpty else { return }
    if (try? parts.records.remove(server)) != nil { records?[server] = nil }
  }

  // MARK: The account's own messages

  /// Tells the servers that announce messages to `account` of its own copy of one, before a relay has it: what it wrote
  /// on this phone is no news here. The copy does not wait longer than `limit` for that.
  func keepQuiet(about copy: EventID, of account: PublicKey, limit: Duration = .seconds(3)) async {
    let places = open().compactMap { server, record -> Place? in
      guard record.isOn(for: account), record.registrations[account]?.stored?.kinds.contains(.message) == true else {
        return nil
      }
      return Place(server: server, account: account)
    }
    guard !places.isEmpty else { return }
    await withTaskGroup { group in
      group.addTask {
        await withDiscardingTaskGroup { group in
          for place in places { group.addTask { await self.keepQuiet(about: copy, at: place) } }
        }
      }
      group.addTask { try? await Task.sleep(for: limit) }
      await group.next()
      group.cancelAll()
    }
  }

  private func keepQuiet(about copy: EventID, at place: Place) async {
    guard let document = await known(place.server), let registration = registration(at: place),
      let request = document.keepQuiet(about: copy, registration)
    else { return }
    _ = await parts.ask(request)
  }
}
