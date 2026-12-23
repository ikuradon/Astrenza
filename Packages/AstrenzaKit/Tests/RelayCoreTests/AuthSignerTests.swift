import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

/// Every context update rechecks that a signer is available (decisions R13 and S3).
struct AuthSignerTests {
  static let relay = AuthRoundTests.relay
  static let ownWithoutSigner = AuthContext(isOwnRelay: true, hasSigner: false)
  static let other = AuthContext(isOwnRelay: false, hasSigner: true)
  static let cannotServe = cannotServe(relay)

  static func cannotServe(_ relay: RelayURL) -> [AuthMachine.Command] {
    [.routeCannotServe(relay, reason: "AUTH required without a signer"), .fail("AUTH needs a signer")]
  }

  /// Gate probe (A1): the signer is removed while signing, own-relay permission stays.
  @Test func removingTheSignerWhileSigningEndsTheRound() throws {
    var machine = AuthRoundTests.signing("c1")
    let request = try #require(AuthRoundTests.pending(machine))
    let removed = AuthRoundTests.plain(machine.handle(.updateContext(Self.ownWithoutSigner), now: .zero))
    #expect(removed == Self.cannotServe)
    #expect(machine.phase == .cannotServe)
    // No further sign on a rotating challenge, and the outstanding result is not sent.
    #expect(AuthRoundTests.plain(machine.handle(.challenge("c2"), now: .zero)).isEmpty)
    #expect(AuthRoundTests.plain(machine.handle(AuthTests.answer(request), now: .zero)).isEmpty)
    #expect(machine.authEventIDs.isEmpty)
    #expect(AuthRoundTests.plain(machine.handle(.refused, now: .zero)) == Self.cannotServe)
  }

  @Test func removingTheSignerWhileWaitingForAChallengeEndsTheRound() {
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: AuthRoundTests.own)
    _ = machine.handle(.refused, now: .zero)
    #expect(machine.phase == .awaitingChallenge)
    #expect(AuthRoundTests.plain(machine.handle(.updateContext(Self.ownWithoutSigner), now: .zero)) == Self.cannotServe)
    #expect(AuthRoundTests.plain(machine.handle(.challenge("c"), now: .zero)).isEmpty)
  }

  /// Gate probe (A3): the signer is removed while the prompt is open.
  @Test func removingTheSignerWhileThePromptIsOpenWithdrawsIt() {
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: Self.other)
    _ = machine.handle(.challenge("c"), now: .zero)
    let prompt = AuthTests.prompt(relay: Self.relay)
    #expect(AuthRoundTests.plain(machine.handle(.refused, now: .zero)) == [.askUser(prompt)])
    let removed = AuthRoundTests.plain(
      machine.handle(.updateContext(AuthContext(isOwnRelay: false, hasSigner: false)), now: .zero))
    #expect(removed == [.withdrawPrompt(prompt)] + Self.cannotServe)
    // A later "allow" is only remembered.
    #expect(
      AuthRoundTests.plain(machine.handle(.userAnswered(prompt, .allow), now: .zero)) == [
        .rememberAnswer(Self.relay, .allow)
      ])
    #expect(machine.phase == .cannotServe)
  }

  @Test func aContextUpdateWithTheSignerStillThereChangesNothing() throws {
    var machine = AuthRoundTests.signing("c")
    let request = try #require(AuthRoundTests.pending(machine))
    #expect(AuthRoundTests.plain(machine.handle(.updateContext(AuthRoundTests.own), now: .zero)).isEmpty)
    #expect(machine.phase == .signing(request))
  }
}
