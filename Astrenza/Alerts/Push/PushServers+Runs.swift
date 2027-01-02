import Foundation
import NostrCrypto
import NostrKit
import PushCore
import PushStore

/// Registering at a push server, step by step (`PushRun` decides what is next), and ending it.
extension PushServers {
  /// Another registration still needs the phone's part, the bridge's silent push above all, which does not say what it is
  /// for. So there is one at a time; who waits for a signer is past that, and holds nobody up.
  var isPhoneBusy: Bool {
    runs.values.contains { run in if case .working(let step) = run.machine.phase { step < .signature } else { false } }
  }

  /// Waits until nobody needs it any more, for 20 seconds at most.
  func phoneIsFree() async {
    for _ in 0..<80 where isPhoneBusy { try? await Task.sleep(for: .milliseconds(250)) }
  }

  func turnOn(_ place: Place) async { await begin(place, changesOnly: false) }

  /// Tells the server what the account is told of now. It needs a signature, so it happens by a tap alone.
  func save(_ place: Place) async { await begin(place, changesOnly: true) }

  private func begin(_ place: Place, changesOnly: Bool) async {
    guard !isWorking(at: place), !ending.contains(place), changesOnly || !isPhoneBusy, let build else { return }
    guard let document = document(of: place.server), let offer = offer(at: place) else { return }
    notEnded.remove(place)
    let lists = await PushLists.newest(of: place.account, in: backend)
    guard
      let order = PushRun.Order(
        document, offer, build: build, account: place.account, lists: lists, changesOnly: changesOnly)
    else { return }
    var record = open()[place.server] ?? PushRecord(server: place.server)
    record.name = document.name
    // Without a place for its keys nothing is begun.
    let isKept = keep(record)
    guard !isWorking(at: place), changesOnly || !isPhoneBusy else { return }
    forget(place)
    var machine = PushRun(order, record)
    if !isKept {
      // Nobody is asked for anything that could not be kept.
      _ = machine.step(.begin, now: now())
      _ = machine.step(.notKept, now: now())
    }
    runs[place] = Run(machine: machine)
    guard isKept else { return }
    step(place, .begin)
    // From an earlier try.
    takeCodes()
  }

  func isWorking(at place: Place) -> Bool {
    if case .working = runs[place]?.machine.phase { true } else { false }
  }

  /// Stops waiting, for a signer above all. What was reached stays for the next try.
  func stop(_ place: Place) { forget(place) }

  private func forget(_ place: Place) {
    runs[place] = nil
    for task in tasks.removeValue(forKey: place) ?? [] { task.cancel() }
  }

  /// Everything a step asks for is begun, and its outcome is the next step.
  func step(_ place: Place, _ input: PushRun.Input) {
    guard var run = runs[place] else { return }
    let commands = run.machine.step(input, now: now())
    run.isLate = false
    runs[place] = run
    for command in commands {
      if case .keep(let change) = command {
        if !keep(change, at: place.server) { return step(place, .notKept) }
      } else {
        carryOut(command, at: place)
      }
    }
    if run.machine.phase == .done { forget(place) }
  }

  private func carryOut(_ command: PushRun.Command, at place: Place) {
    switch command {
    case .askPermission:
      begin(at: place) { [center] in .permission(await center.askPermission()) }
    case .askDevice:
      // Where Apple cannot be reached, iOS says nothing at all.
      wait(at: place) { $0.step(place, .device(nil)) }
      parts.askDevice()
    case .send(let request):
      begin(at: place) { [parts] in .answer(await parts.ask(request)) }
    case .awaitPush:
      wait(at: place) { $0.runs[place]?.isLate = true }
    case .sign(let draft):
      begin(at: place) { [weak self] in
        do throws(WriteProblem) {
          guard let sign = self?.sign else { throw .notReady }
          return .signed(try await sign(place.account, draft))
        } catch {
          self?.runs[place]?.unsigned = error
          return .signed(nil)
        }
      }
    case .keep: break
    }
  }

  private func begin(at place: Place, _ work: @escaping @MainActor () async -> PushRun.Input) {
    let task = Task { [weak self] in
      let input = await work()
      if !Task.isCancelled { self?.step(place, input) }
    }
    tasks[place, default: []].append(task)
  }

  /// Calls `isOver` unless the run has gone on by then.
  private func wait(at place: Place, _ isOver: @escaping @MainActor (PushServers) -> Void) {
    let phase = runs[place]?.machine.phase
    let task = Task { [weak self, patience = parts.patience] in
      try? await Task.sleep(for: patience)
      guard !Task.isCancelled, let self, runs[place]?.machine.phase == phase else { return }
      isOver(self)
    }
    tasks[place, default: []].append(task)
  }

  // MARK: What iOS brings

  /// Nil: Apple gave none.
  func deviceCame(_ token: Data?) {
    let hex = token.map { Hex.encode($0) }
    for (place, run) in runs where run.machine.phase == .working(.device) { step(place, .device(hex)) }
  }

  /// The bridge's code, by a push nobody sees. It does not say for what it is, and only one registration waits for one.
  func codeCame(_ code: String) {
    for place in runs.keys where isWorking(at: place) { step(place, .code(code)) }
  }

  /// The codes with which servers begin, as the notification extension left them. A registration whose page was left
  /// meanwhile begins all the same: this takes no signature.
  func takeCodes() {
    for code in parts.folder?.pushed().codes(at: now()) ?? [] {
      guard let record = open().values.first(where: { $0.server.name == code.server }) else { continue }
      let waiting = runs.keys.filter { $0.server == record.server && isWorking(at: $0) }
      for place in waiting { step(place, .activation(code.code, id: code.registration)) }
      let registered = record.registrations.first { $0.value.id == code.registration && $0.value.status == .waiting }
      guard let (account, registration) = registered else { continue }
      let place = Place(server: record.server, account: account)
      guard !waiting.contains(place), activating.insert(place).inserted else { continue }
      Task {
        await activate(registration, at: place, with: code.code)
        activating.remove(place)
      }
    }
  }

  private func activate(_ registration: PushRegistration, at place: Place, with code: String) async {
    var document = document(of: place.server)
    if document == nil { document = await read(place.server) }
    guard let request = document?.activate(registration, code: code), await parts.ask(request)?.status == 204 else {
      return
    }
    // It may have ended or begun anew meanwhile.
    guard records?[place.server]?.registrations[place.account] == registration, !isWorking(at: place) else { return }
    _ = keep(.registration(registration.activated(), place.account), at: place.server)
  }

  // MARK: Ending it

  /// Has the server forget the account, and the bridge the handle when nobody is left at that server. It needs no
  /// signature. What could not be ended stays on the list.
  func turnOff(_ place: Place) async {
    guard let registration = open()[place.server]?.registrations[place.account], ending.insert(place).inserted else {
      return
    }
    defer { ending.remove(place) }
    forget(place)
    notEnded.remove(place)
    if registration.id != nil {
      guard let request = await read(place.server)?.end(registration), let answer = await parts.ask(request),
        answer.isEnded
      else {
        notEnded.insert(place)
        return
      }
    }
    guard keep(.registration(nil, place.account), at: place.server), let record = records?[place.server] else { return }
    await leave(record)
  }

  /// Nobody of this phone is at the server any more: the bridge hands nothing on from there, and its keys go.
  private func leave(_ record: PushRecord) async {
    guard record.registrations.isEmpty else { return }
    if let handle = record.handle, let request = PushRequest.giveUp(handle) { _ = await parts.ask(request) }
    // Somebody may have begun anew there.
    guard records?[record.server]?.registrations.isEmpty == true,
      !runs.keys.contains(where: { $0.server == record.server })
    else { return }
    if (try? parts.records.remove(record.server)) != nil { records?[record.server] = nil }
  }

  /// Another way was chosen: no server sends anything any more.
  func turnOffAll() async {
    for (server, record) in open() {
      for account in record.registrations.keys { await turnOff(Place(server: server, account: account)) }
    }
  }

  /// The account left this device. Its registrations end, and are forgotten here even where nobody answered.
  func removed(_ account: PublicKey) async {
    for server in open().keys {
      let place = Place(server: server, account: account)
      forget(place)
      await turnOff(place)
      guard records?[server]?.registrations[account] != nil else { continue }
      notEnded.remove(place)
      if keep(.registration(nil, account), at: server), let record = records?[server] { await leave(record) }
    }
  }
}
