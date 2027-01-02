import Foundation
import NostrCrypto
import NostrKit
import PushCore
import PushStore

/// Registering at a push server, step by step: `PushRun` decides what is next.
extension PushServers {
  /// Another registration still needs the phone's part, the bridge's silent push above all, which does not say what it is
  /// for. So there is one at a time; who waits for a signer is past that, and holds nobody up. What goes on unasked
  /// makes room.
  var isPhoneBusy: Bool { runs.values.contains { $0.needsPhone && !$0.isQuiet } }

  /// Waits until nobody needs it any more, for 20 seconds at most.
  func phoneIsFree() async {
    for _ in 0..<80 where runs.values.contains(where: \.needsPhone) { try? await Task.sleep(for: .milliseconds(250)) }
  }

  func turnOn(_ place: Place) async { await begin(place, .register) }

  /// Tells the server what the account is told of now. It needs a signature, so it happens by a tap alone.
  func save(_ place: Place) async { await begin(place, .change) }

  private func begin(_ place: Place, _ purpose: PushRun.Purpose) async {
    let isChange = purpose == .change
    let lists = await PushLists.newest(of: place.account, in: backend)
    // From here on nothing is waited for: what begins is what is chosen now.
    guard !isWorking(at: place), isChange || !isPhoneBusy, let build else { return }
    guard let document = document(of: place.server), let offer = offer(at: place) else { return }
    guard
      let order = PushRun.Order(
        document, offer, build: build, account: place.account, lists: lists, purpose: purpose)
    else { return }
    var record = open()[place.server] ?? PushRecord(server: place.server)
    record.name = document.name
    record.renewKeys()
    // Without a place for its keys nothing is begun.
    let isKept = keep(record)
    for (other, run) in runs where run.isQuiet || other == place { forget(other) }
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

  /// What the user tapped for goes on there.
  func isWorking(at place: Place) -> Bool { run(at: place).map { $0.step != nil } ?? false }

  /// What a page tells of.
  func run(at place: Place) -> Run? { runs[place].flatMap { $0.isQuiet || $0.isUnwanted ? nil : $0 } }

  /// The same while it goes on, or while another try is possible. Something else may have been chosen since it stopped, and
  /// then the page says why the server cannot be used like that.
  func shownRun(at place: Place, for offer: PushOffer) -> Run? {
    let isChange = registration(at: place)?.hasStopped == false
    return run(at: place).flatMap {
      $0.step != nil || (isChange ? offer.takesChange : offer.obstacle == nil) ? $0 : nil
    }
  }

  /// Stops waiting, for a signer above all. What was reached stays for the next try.
  func stop(_ place: Place) { forget(place) }

  func forget(_ place: Place) {
    runs[place] = nil
    for task in tasks.removeValue(forKey: place) ?? [] { task.cancel() }
  }

  /// Everything a step asks for is begun, and its outcome is the next step.
  func step(_ place: Place, _ input: PushRun.Input) {
    // The server's first push can be quicker than its answer, and nobody knew yet what the code in it was for.
    if case .answer = input, runs[place]?.step == .registration { takeCodes() }
    guard var run = runs[place] else { return }
    let commands = run.machine.step(input, now: now())
    run.isLate = false
    runs[place] = run
    for command in commands {
      if case .keep(let change) = command {
        if !keep(change, at: place.server) { return step(place, .notKept) }
      } else if !run.isUnwanted {
        carryOut(command, at: place)
      }
    }
    if run.isUnwanted, !run.machine.isBeingRegistered {
      // The answer came, and with it what the registration is ended with. Nobody signs for it again, and it is not on for
      // a moment: the app may be ended in it.
      leave(place)
      Task { await endLeft(at: place.server) }
      return
    }
    guard run.step == nil else { return }
    if run.isQuiet {
      forget(place)
      Task {
        // It may have moved away from another address.
        await handBack(to: place.server)
        await mend()
      }
    } else if run.machine.phase == .done {
      forget(place)
      forgetDraft(at: place)
      // Its lists may have been too large to go along, and it is told only now whose posts.
      Task { await keepUp(at: place.server) }
    }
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
      wait(at: place) { push in
        // It is asked for again another time.
        if push.runs[place]?.isQuiet == true { push.forget(place) } else { push.runs[place]?.isLate = true }
      }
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
    device = hex ?? device
    for (place, run) in runs where run.step == .device { step(place, .device(hex)) }
    if hex != nil { Task { await mend() } }
  }

  /// The bridge's code, by a push nobody sees. It does not say for what it is, and only one registration waits for one.
  func codeCame(_ code: String) {
    for (place, run) in runs where run.step != nil { step(place, .code(code)) }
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
}

extension PushServers.Run {
  /// Nil: it has stopped.
  var step: PushRun.Step? { if case .working(let step) = machine.phase { step } else { nil } }

  fileprivate var needsPhone: Bool { step.map { $0 < .signature } ?? false }
}
