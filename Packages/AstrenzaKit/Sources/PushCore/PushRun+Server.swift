import Foundation
import NostrCrypto
import NostrKit

/// The push server's part of a registration, and the only one the account signs for.
extension PushRun {
  mutating func register() -> [Command] {
    guard let handle else { return fail(.nonsense) }
    let place = PushPlace(handle: handle, keys: record.keys, proof: proof)
    func request(_ lists: [Event]) -> PushRequest? {
      order.server.register(registration, at: place, wish: order.wish, lists: lists)
    }
    var wanted = later.isEmpty ? request(order.lists) : request([])
    if let size = wanted?.body?.count, size > order.server.maximumBody {
      (later, wanted) = (order.lists, request([]))
    }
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
      guard let new = PushRegistration(answer.json, after: registration) else { return fail(.nonsense) }
      registration = new
      let kept = Command.keep(.registration(new, order.account))
      return [kept] + sendLists(asksAgain: answer.status == 200)
    }
    let refusal = answer.refusal
    switch refusal.reason {
    case .signature where !hasSignedAgain:
      // Once, with its own time where it tells it. Never in a loop.
      hasSignedAgain = true
      if let time = refusal.time { ahead = time - now }
      return ask(waiting?.request)
    case .tooLarge where later.isEmpty && !order.changesOnly && !order.lists.isEmpty:
      later = order.lists
      return register()
    case .generation where order.changesOnly:
      guard let generation = refusal.generation, !hasSignedAgain else { return fail(.refused(refusal)) }
      hasSignedAgain = true
      registration.generation = generation
      return ask(order.server.change(registration, to: order.wish))
    case .gone where order.changesOnly:
      phase = .failed(.registration, .refused(refusal))
      return [.keep(.registration(nil, order.account))]
    default: return fail(.refused(refusal))
    }
  }

  /// One after the other, without asking the account again. One that is not taken is sent again some other time.
  mutating func sendLists(asksAgain: Bool = false) -> [Command] {
    while !later.isEmpty {
      let list = later.removeFirst()
      guard let request = order.server.send(list, for: registration),
        request.body.map({ $0.count <= order.server.maximumBody }) ?? true
      else { continue }
      isSendingLists = true
      return send(.registration, request)
    }
    isSendingLists = false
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

  mutating func finish() -> [Command] {
    phase = .done
    return []
  }
}
