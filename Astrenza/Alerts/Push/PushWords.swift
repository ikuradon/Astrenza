import Foundation
import PushCore

// What the pages of the push servers say of each state (docs/spec.md, "Notifications").

extension PushServers.Page {
  /// Why it is no use.
  var trouble: String? {
    switch self {
    case .asking, .read: nil
    case .silent: String(localized: "This server does not answer.")
    case .unreadable(.notAPushServer): String(localized: "There is no push server at this address.")
    case .unreadable(.otherVersion):
      String(localized: "This server speaks a newer version than Astrenza knows, so it cannot be used.")
    }
  }
}

extension PushOffer {
  /// While it `needsYes`.
  static var needsYesLine: String {
    String(localized: "This server has nothing else for this account. Switch on something above first.")
  }
}

extension PushOffer.Obstacle {
  var line: String {
    switch self {
    case .paid: String(localized: "This server costs something, which Astrenza cannot pay yet.")
    case .bridge:
      String(
        localized: """
          This server does not send to the bridge this version of Astrenza uses. Whoever runs it can change that.
          """)
    case .follows:
      String(localized: "You chose to hear only from people you follow, and this server cannot keep to that.")
    case .off: String(localized: "Notifications about this account are off. Turn them on first.")
    case .nothing: String(localized: "This server has nothing of what this account is told of.")
    }
  }
}

extension PushRun.Step {
  /// While it goes on.
  var now: LocalizedStringResource {
    switch self {
    case .permission: "iOS asks whether notifications may come…"
    case .device: "Asking Apple for an address of this iPhone…"
    case .handle: "Asking the bridge for an address for this server…"
    case .code: "Waiting for a silent push from Apple…"
    case .proof: "Asking the bridge to confirm this iPhone…"
    case .signature: "Waiting for your signature…"
    case .registration: "Telling the server…"
    case .activation: "Waiting for the server’s first push…"
    }
  }

  /// Where it stopped.
  fileprivate var stopped: String {
    switch self {
    case .permission: String(localized: "iOS does not allow notifications.")
    case .device: String(localized: "Apple gave no address for this iPhone.")
    case .handle: String(localized: "The bridge gave no address for this server.")
    case .code: String(localized: "The bridge did not take the code of the silent push.")
    case .proof: String(localized: "The bridge did not confirm this iPhone.")
    case .signature: String(localized: "Your account did not sign.")
    case .registration: String(localized: "The server did not take it.")
    case .activation: String(localized: "The server did not take the code of its first push.")
    }
  }
}

extension PushRun.Problem {
  /// Which step it was, and why. `unsigned`: what the signer said.
  func line(at step: PushRun.Step, unsigned: WriteProblem?) -> String {
    switch self {
    case .notKept: String(localized: "This iPhone could not keep the keys for it. Unlock it and try again.")
    case .notSigned: Sentences.joined(step.stopped, unsigned?.message ?? "")
    default: Sentences.joined(step.stopped, reason)
    }
  }

  private var reason: String {
    switch self {
    case .notAllowed: String(localized: "Allow them in iPhone Settings, then try again.")
    case .noDevice: String(localized: "Check the connection and try again.")
    case .silence: String(localized: "There was no answer.")
    case .nonsense: String(localized: "The answer made no sense.")
    case .refused(let refusal): refusal.reason.line
    case .notSigned, .notKept: ""
    }
  }
}

extension PushRefusal.Reason {
  fileprivate var line: String {
    switch self {
    case .closed, .paid, .bridge, .proof, .limit, .tooLarge, .request: final
    case .signature: String(localized: "The signature did not count. Check the date and time of this iPhone.")
    case .gone, .generation: String(localized: "Something changed there meanwhile. Try again.")
    case .code: String(localized: "It was wrong or too old. Try again.")
    case .away: String(localized: "Something between it and Apple does not answer. Try again later.")
    case .bridgeBroken: String(localized: "The bridge has a problem with Apple, which only whoever runs it can solve.")
    case .device: String(localized: "Apple does not know this installation of Astrenza. Try again.")
    case .rate: String(localized: "That was too often. Try again later.")
    case .full: String(localized: "It is full at the moment. Try again later.")
    case .trouble: String(localized: "It has a problem itself. Try again later.")
    }
  }

  /// Another try changes nothing by itself.
  private var final: String {
    switch self {
    case .closed: String(localized: "It takes only whom its operator lets in. Ask them about your account.")
    case .paid: PushOffer.Obstacle.paid.line
    case .bridge: PushOffer.Obstacle.bridge.line
    case .proof: String(localized: "It does not trust the bridge’s word. Whoever runs it can change that.")
    case .limit: String(localized: "It takes no more from this account.")
    case .tooLarge: String(localized: "Your lists are too large for it.")
    default: String(localized: "It did not understand what Astrenza asked.")
    }
  }
}
