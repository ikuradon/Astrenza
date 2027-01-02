import Foundation
import NostrCrypto
import NostrKit

/// Registers one account at one push server, step by step, or changes what is registered there (docs/spec.md,
/// "Notifications"; decision 0020). Sans-I/O: it says what to do and is told what came of it. Every step that fails is
/// named, and `begin` starts again with what was reached: a handle stays, and so does the id of a registration whose
/// answer got lost.
///
/// It also mends the way from the server to this phone (`Purpose.mend`), by itself and without a signature.
public struct PushRun: Sendable {
  public enum Step: Int, Hashable, Sendable, CaseIterable, Comparable {
    /// iOS asks the user whether notifications may come.
    case permission
    /// Apple's name for this installation of the app.
    case device
    /// The bridge gives out an address for this server alone.
    case handle
    /// Its code has to arrive as a push, in the background.
    case code
    case proof
    /// The account signs, once.
    case signature
    case registration
    /// The server's first push has to arrive, with a code.
    case activation

    public static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
  }

  public enum Phase: Hashable, Sendable {
    case idle
    case working(Step)
    case failed(Step, Problem)
    case done
  }

  public enum Problem: Hashable, Sendable {
    /// The user said no, here or in the settings of iOS.
    case notAllowed
    /// iOS did not get a device token.
    case noDevice
    /// Nobody answered.
    case silence
    /// The answer made no sense.
    case nonsense
    case refused(PushRefusal)
    /// The account's signer said no or did not answer: the app's own words say why.
    case notSigned
    /// The Keychain did not take what has to be kept.
    case notKept
  }

  public enum Input: Sendable {
    case begin
    case permission(Bool)
    /// As hex; nil: iOS has none.
    case device(String?)
    /// To the last request; nil: nobody answered.
    case answer(PushAnswer?)
    /// The bridge's code, by a push in the background. It may come before the bridge's answer does.
    case code(String)
    /// The server's code, by its first push.
    case activation(String, id: String)
    /// Nil: not signed.
    case signed(Event?)
    case notKept
  }

  public enum Command: Sendable {
    case askPermission
    case askDevice
    case send(PushRequest)
    /// A push has to arrive, which iOS may hold back: the app says so after a while.
    case awaitPush
    case sign(EventDraft)
    /// Before anything that comes after it.
    case keep(PushRecord.Change)
  }

  public enum Purpose: Hashable, Sendable {
    /// The account is not registered there, or not any more.
    case register
    /// Only what it is told of changes.
    case change
    /// Pushes find this phone again: the bridge hears of the device token, and where the server needs another address it
    /// gets one with the registration's token. Nobody is asked for anything.
    case mend
  }

  /// What is registered.
  public struct Order: Sendable {
    let server: PushServerDocument
    let build: PushBuild
    let account: PublicKey
    let wish: PushWish
    let tellsBridge: Bool
    /// The account's newest signed lists (`PushRun.listKinds`).
    let lists: [Event]
    let purpose: Purpose

    /// Nil when the server cannot be used, or cannot be told of the change.
    public init?(
      _ server: PushServerDocument, _ offer: PushOffer, build: PushBuild, account: PublicKey, lists: [Event],
      purpose: Purpose = .register
    ) {
      guard purpose == .change ? offer.takesChange : offer.obstacle == nil else { return nil }
      (self.server, self.build, self.account, self.purpose) = (server, build, account, purpose)
      (wish, tellsBridge) = (offer.wish, offer.tellsBridge)
      self.lists = lists.filter { $0.pubkey == account && offer.wish.listKinds.contains($0.kind) }
    }

    /// To mend what is registered.
    public init(mending account: PublicKey, at server: PushServerDocument, build: PushBuild) {
      (self.server, self.build, self.account, purpose) = (server, build, account, .mend)
      (wish, tellsBridge, lists) = (PushWish(nil), server.tells(build.bridge), [])
    }
  }

  /// A code of an earlier try may arrive late, and is no reason to give up. The bridge takes five.
  private static let codeTries = 3

  public internal(set) var phase = Phase.idle
  let order: Order
  let record: PushRecord
  var handle: PushHandle?
  var registration: PushRegistration
  var device = ""
  var code: String?
  var isVerifying = false
  var triesLeft = 0
  /// A handle the bridge does not know any more is made anew, and a wrong clock is set right, once each.
  var hasNewHandle = false
  var hasNewProof = false
  var hasSignedAgain = false
  /// This phone's time, and how far the server's clock is ahead of it.
  var now: Int64 = 0
  var ahead: Int64 = 0
  var proof: PushProof?
  var blind: String?
  var waiting: (request: PushRequest, draft: EventDraft)?
  /// The lists stay out, as they were too large beside the rest: each goes by itself afterwards (`PushUpkeep`).
  var leavesOutLists = false
  var activation: (code: String, id: String)?
  var isActivating = false

  public init(_ order: Order, _ record: PushRecord) {
    (self.order, self.record) = (order, record)
    handle = record.handle
    registration = record.registrations[order.account] ?? PushRegistration()
  }

  /// `now`: this phone's time.
  public mutating func step(_ input: Input, now: Int64) -> [Command] {
    self.now = now
    switch (input, phase) {
    case (.begin, _): return begin()
    case (.notKept, _): return fail(.notKept)
    case (.code, _), (.activation, _): return push(input)
    case (.permission(let isGiven), .working(.permission)):
      return isGiven ? go(.device, [.askDevice]) : fail(.notAllowed)
    case (.device(let device), .working(.device)):
      guard let device, !device.isEmpty else { return fail(.noDevice) }
      self.device = device
      return askForHandle()
    case (.signed(let event), .working(.signature)):
      guard let waiting, let event, waiting.draft.isSigned(as: event, by: order.account) else {
        return fail(.notSigned)
      }
      return go(.registration, [.send(waiting.request.signed(by: event))])
    case (.answer(let answer), .working(let step)):
      return answer.map { take($0, at: step) } ?? noAnswer()
    case (.permission, _), (.device, _), (.signed, _), (.answer, _): return []
    }
  }

  /// What arrived by push, perhaps before it is waited for.
  private mutating func push(_ input: Input) -> [Command] {
    switch input {
    case .code(let code):
      self.code = code
      return phase == .working(.code) && !isVerifying ? verify() : []
    case .activation(let code, let id):
      activation = (code, id)
      return phase == .working(.activation) ? activate() : []
    default: return []
    }
  }

  mutating func begin() -> [Command] {
    (code, isVerifying, isActivating) = (nil, false, false)
    (proof, blind, leavesOutLists) = (nil, nil, false)
    (hasNewHandle, hasNewProof, hasSignedAgain) = (false, false, false)
    return switch order.purpose {
    case .register: go(.permission, [.askPermission])
    case .change: ask(order.server.change(registration, to: order.wish))
    case .mend: go(.device, [.askDevice])
    }
  }

  mutating func go(_ step: Step, _ commands: [Command]) -> [Command] {
    phase = .working(step)
    return commands
  }

  mutating func send(_ step: Step, _ request: PushRequest?) -> [Command] {
    phase = .working(step)
    guard let request else { return fail(.nonsense) }
    return [.send(request)]
  }

  mutating func fail(_ problem: Problem) -> [Command] {
    guard case .working(let step) = phase else { return [] }
    phase = .failed(step, problem)
    return []
  }

  mutating func noAnswer() -> [Command] {
    isVerifying = false
    // Nobody sent the code again: it may still come.
    if phase == .working(.activation), !isActivating { return [] }
    return fail(.silence)
  }

  mutating func take(_ answer: PushAnswer, at step: Step) -> [Command] {
    switch step {
    case .handle: handled(answer)
    case .code: verified(answer)
    case .proof: proven(answer)
    case .registration: if order.purpose == .mend { moved(answer) } else { registered(answer) }
    case .activation: activated(answer)
    case .permission, .device, .signature: []
    }
  }

  // MARK: The bridge

  /// A verified handle with the same device token is as good as new. Whoever mends asks the bridge all the same, once a
  /// day.
  mutating func askForHandle() -> [Command] {
    guard let handle, handle.isFor(order.server.key, order.build) else { return makeHandle() }
    let isKnown = handle.isVerified && handle.device == PushHandle.fingerprint(device)
    if isKnown, order.purpose != .mend || handle.wasChecked(at: now) { return prove() }
    return send(.handle, .token(handle, device: device))
  }

  mutating func makeHandle() -> [Command] {
    handle = nil
    return send(.handle, .handle(order.build, device: device, for: order.server.key))
  }

  mutating func handled(_ answer: PushAnswer) -> [Command] {
    if var known = handle {
      switch (answer.status, answer.refusal.reason) {
      case (200, _), (202, _):
        known.device = PushHandle.fingerprint(device)
        (known.isVerified, known.checkedAt) = (answer.status == 200, now)
        handle = known
        let kept = Command.keep(.handle(known))
        return [kept] + (known.isVerified ? prove() : awaitCode())
      // The bridge does not have it any more.
      case (_, .signature), (_, .gone):
        guard !hasNewHandle else { return fail(.refused(answer.refusal)) }
        hasNewHandle = true
        return [.keep(.givenBack(known))] + makeHandle()
      default: return fail(.refused(answer.refusal))
      }
    }
    guard answer.status == 201 else { return fail(.refused(answer.refusal)) }
    guard let new = PushHandle(answer, for: order.server.key, order.build, device: device, at: now) else {
      return fail(.nonsense)
    }
    handle = new
    return [.keep(.handle(new))] + awaitCode()
  }

  mutating func awaitCode() -> [Command] {
    triesLeft = Self.codeTries
    phase = .working(.code)
    if code != nil { return verify() }
    return [.awaitPush]
  }

  mutating func verify() -> [Command] {
    guard let handle, let code else { return fail(.nonsense) }
    (self.code, isVerifying) = (nil, true)
    return send(.code, .verify(handle, code: code))
  }

  mutating func verified(_ answer: PushAnswer) -> [Command] {
    isVerifying = false
    guard answer.status == 200 else {
      triesLeft -= 1
      guard answer.refusal.reason == .code, triesLeft > 0 else { return fail(.refused(answer.refusal)) }
      // It was one of an earlier try: the right one is on its way, or here already.
      return code == nil ? [.awaitPush] : verify()
    }
    guard var proven = handle else { return fail(.nonsense) }
    proven.isVerified = true
    handle = proven
    return [.keep(.handle(proven))] + prove()
  }

  mutating func prove() -> [Command] {
    guard let handle else { return fail(.nonsense) }
    if order.purpose == .mend {
      // The server sends to it already, and has not given this way up.
      if registration.handle == handle.id, registration.status != .gone { return finish() }
      // The bridge would learn whose phone it is, which the server's page has to say before the user's next tap.
      if order.tellsBridge { return end() }
    }
    guard order.server.wantsProof(from: order.build.bridge) else { return register() }
    let isBlinded = !order.tellsBridge
    blind = isBlinded ? PushProof.newBlind() : nil
    let recipient = blind.map { PushProof.recipientHash(of: order.account, blind: $0) } ?? order.account.hex
    return send(.proof, .proof(handle, recipient: recipient, isBlinded: isBlinded, keys: record.keys))
  }

  mutating func proven(_ answer: PushAnswer) -> [Command] {
    guard answer.status == 200 else {
      // The handle was not verified after all, or is gone: once more from there.
      guard [.proof, .signature, .gone].contains(answer.refusal.reason), !hasNewProof, let handle else {
        return fail(.refused(answer.refusal))
      }
      hasNewProof = true
      return send(.handle, .token(handle, device: device))
    }
    guard let proof = PushProof(answer.json?["bridge_proof"], blind: blind) else { return fail(.nonsense) }
    self.proof = proof
    return register()
  }
}
