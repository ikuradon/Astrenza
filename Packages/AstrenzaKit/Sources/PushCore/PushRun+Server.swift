import Foundation
import NostrCrypto
import NostrKit

/// The push server's part of a registration, and the only one the account signs for.
extension PushRun {
  /// The server was sent what the account signed, and only its answer brings what a new registration is ended with.
  public var isBeingRegistered: Bool { phase == .working(.registration) && order.purpose == .register }

  mutating func change() -> [Command] { takeBack() + ask(order.server.change(registration, to: order.wish)) }

  /// A yes that is taken back counts from the tap on, whatever becomes of it at the server.
  mutating func takeBack() -> [Command] {
    guard !registration.agreed.isSubset(of: order.wish.agreed) else { return [] }
    registration.agreed.formIntersection(order.wish.agreed)
    return [.keep(.registration(registration, order.account))]
  }

  mutating func register() -> [Command] {
    guard let handle else { return fail(.nonsense) }
    let place = PushPlace(handle: handle, keys: record.keys, proof: proof)
    if order.purpose == .mend { return send(.registration, order.server.move(registration, to: place)) }
    func request(_ lists: [Event]) -> PushRequest? {
      order.server.register(registration, at: place, wish: order.wish, lists: lists)
    }
    var wanted = leavesOutLists ? request([]) : request(order.lists)
    if let size = wanted?.body?.count, size > order.server.maximumBody { wanted = request([]) }
    return [.keep(.registration(registration, order.account))] + ask(wanted)
  }

  /// Has the account sign, by a tap of the user that led here.
  mutating func ask(_ request: PushRequest?) -> [Command] {
    phase = .working(.signature)
    guard let request else { return fail(.nonsense) }
    let draft = request.draft(now: now + ahead)
    waiting = (request, draft)
    return [.sign(draft)]
  }

  mutating func registered(_ answer: PushAnswer) -> [Command] {
    if answer.status == 200 || answer.status == 201 {
      // A 200 to a new registration is one the server had already: what it has stored counts, and the page shows where
      // that is something else than the account wants.
      let moved = order.purpose == .change ? nil : handle
      guard
        let new = PushRegistration(answer.json, after: registration, to: moved, for: order.wish, at: now)
      else { return fail(.nonsense) }
      registration = new
      let kept = Command.keep(.registration(new, order.account))
      return [kept] + awaitActivation(asksAgain: answer.status == 200)
    }
    let refusal = answer.refusal
    switch refusal.reason {
    case .signature where !hasSignedAgain:
      // Once, with its own time where it tells it. Never in a loop.
      hasSignedAgain = true
      if let time = refusal.time { ahead = time - now }
      return ask(waiting?.request)
    case .tooLarge where !leavesOutLists && order.purpose == .register && !order.lists.isEmpty:
      leavesOutLists = true
      return register()
    case .generation where order.purpose == .change:
      guard let generation = refusal.generation, !hasSignedAgain else { return fail(.refused(refusal)) }
      hasSignedAgain = true
      registration.generation = generation
      return ask(order.server.change(registration, to: order.wish))
    case .gone where order.purpose == .change && answer.saysGone:
      phase = .failed(.registration, .refused(refusal))
      registration.status = .ended
      return [.keep(.registration(registration, order.account))]
    default: return fail(.refused(refusal))
    }
  }

  private mutating func awaitActivation(asksAgain: Bool) -> [Command] {
    guard registration.status == .waiting else { return finish() }
    phase = .working(.activation)
    if activation?.id == registration.id { return activate() }
    // It may have sent the code to an earlier try.
    let again = asksAgain ? order.server.test(registration).map { [Command.send($0)] } ?? [] : []
    return [.awaitPush] + again
  }

  mutating func activate() -> [Command] {
    guard !isActivating, let activation, activation.id == registration.id else { return [] }
    isActivating = true
    return send(.activation, order.server.activate(registration, code: activation.code))
  }

  /// What comes before the code was sent back is the answer to the question for another one, and says nothing.
  mutating func activated(_ answer: PushAnswer) -> [Command] {
    guard isActivating else { return [] }
    isActivating = false
    guard answer.status == 204 else { return fail(.refused(answer.refusal)) }
    registration = registration.activated()
    return [.keep(.registration(registration, order.account))] + finish()
  }

  // MARK: Another address

  /// The server has the address with the registration's token, or does not have the registration any more.
  mutating func moved(_ answer: PushAnswer) -> [Command] {
    let status = answer.json?["status"]?.text.flatMap(PushRegistration.Status.init)
    if answer.status == 200, let status {
      (registration.status, registration.handle, registration.renewedAt) = (status, handle?.id, now)
      registration.expiresAt = answer.json?["expires_at"]?.counted ?? registration.expiresAt
      // A code it may wait for now comes to the notification extension, and goes back from there.
      return [.keep(.registration(registration, order.account))] + finish()
    }
    return answer.needsSignature ? end() : fail(.refused(answer.refusal))
  }

  /// Nothing goes on here before the user's next tap.
  mutating func end() -> [Command] {
    registration.status = .ended
    return [.keep(.registration(registration, order.account))] + finish()
  }

  mutating func finish() -> [Command] {
    phase = .done
    return []
  }
}
