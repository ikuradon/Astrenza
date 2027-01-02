import Foundation
import NostrKit
import RelayCore

/// What keeps a registration going (docs/spec.md, "Push servers"). All of it goes with the registration's own token, so
/// it needs nobody's signature, and no signer hears of it.
public enum PushUpkeep: Hashable, Sendable {
  /// Half of the time the server gave it is over.
  case renew
  /// The server waits for its code, which did not come: once more.
  case code
  /// The account has a newer one than the server.
  case list(Event)
  /// Whose new posts are told of, all that the server takes.
  case people([PublicKey])
}

extension PushRegistration {
  /// What is due now. `lists`: the account's newest. `people`: whom it chose, and not more than the server takes
  /// (`PushServerDocument.maximumPeople`); nil while that cannot be read.
  public func upkeep(lists: [Event], people: [PublicKey]?, at now: Int64) -> [PushUpkeep] {
    guard id != nil, !hasStopped else { return [] }
    var due: [PushUpkeep] = []
    if now - renewedAt >= (ends - renewedAt) / 2 { due.append(.renew) }
    if status == .waiting { due.append(.code) }
    // What goes along with messages waits for a yes, like them.
    let kinds = (stored?.listKinds ?? []).subtracting(agreed.contains(.message) ? [] : [RelayLists.messageRelayKind])
    due += lists.filter { kinds.contains($0.kind) && $0.createdAt > self.lists[$0.kind] ?? .min }.map(PushUpkeep.list)
    // Nobody, too: the server may still have those of an earlier time.
    if let people, agreed.contains(.post), self.people != Self.fingerprint(people) {
      due.append(.people(people))
    }
    return due
  }

  /// The registration after the server's `answer`. Nil: nothing came of it, and it is due again the next time.
  public func after(_ upkeep: PushUpkeep, _ answer: PushAnswer, at now: Int64) -> PushRegistration? {
    var new = self
    guard !answer.needsSignature else {
      new.status = .ended
      return new
    }
    switch upkeep {
    case .renew:
      if answer.status == 200, let date = answer.json?["expires_at"]?.counted {
        (new.expiresAt, new.renewedAt) = (date, now)
      } else if answer.status == 409, answer.refusal.reason == .gone {
        new.status = .gone
      } else {
        return nil
      }
    case .code: return nil
    // One it does not want is not sent at every start.
    case .list(let list):
      guard answer.isLastWord else { return nil }
      new.lists[list.kind] = list.createdAt
    case .people(let people):
      guard answer.isLastWord else { return nil }
      new.people = Self.fingerprint(people)
    }
    return new
  }

  private static func fingerprint(_ people: [PublicKey]) -> String {
    PushHash.hex(people.map(\.hex).sorted().joined().utf8)
  }
}
