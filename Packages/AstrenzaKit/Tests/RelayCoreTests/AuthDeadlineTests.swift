import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

/// Signing is bounded per connection: one deadline from the first signing start, and a number of attempts.
struct AuthDeadlineTests {
  static let relay = AuthRoundTests.relay

  static func timeouts(_ commands: [AuthMachine.Command]) -> [Instant] {
    commands.compactMap { if case .scheduleTimeout(let at) = $0 { at } else { nil } }
  }

  /// Gate probe (A5): ten rotations 119 s apart with a silent signer.
  @Test func aRotatingChallengeDoesNotMoveTheSigningDeadline() {
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: AuthRoundTests.own)
    _ = machine.handle(.challenge("c0"), now: .zero)
    #expect(Self.timeouts(machine.handle(.refused, now: .zero)) == [.seconds(120)])
    let rotated = machine.handle(.challenge("c1"), now: .seconds(119))
    #expect(AuthRoundTests.signs(rotated) == ["c1"], "a rotating challenge may re-sign")
    #expect(Self.timeouts(rotated).allSatisfy { $0 == .seconds(120) }, "the deadline does not move")
    var signs = 1
    for step in 2...10 {
      let output = machine.handle(.challenge("c\(step)"), now: .seconds(Int64(step) * 119))
      signs += AuthRoundTests.signs(output).count
    }
    #expect(signs == 1, "no sign after the deadline")
    #expect(machine.phase == .failed(forNow: true))
    // The failure latches for this connection.
    #expect(
      AuthRoundTests.plain(machine.handle(.refused, now: .seconds(1300))) == [
        .fail("AUTH failed on this connection", forNow: true)
      ])
    // A new connection starts a new deadline.
    _ = machine.handle(.disconnected, now: .seconds(1300))
    _ = machine.handle(.challenge("next"), now: .seconds(1300))
    #expect(Self.timeouts(machine.handle(.refused, now: .seconds(1301))) == [.seconds(1421)])
  }

  @Test func reSignsAreBoundedPerConnection() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthRoundTests.own,
      config: AuthConfig(maxSigningAttempts: 3))
    _ = machine.handle(.challenge("c0"), now: .zero)
    var signs = AuthRoundTests.signs(machine.handle(.refused, now: .zero)).count
    var failures: [AuthMachine.Command] = []
    for step in 1...5 {
      let output = AuthRoundTests.plain(machine.handle(.challenge("c\(step)"), now: .seconds(Int64(step))))
      signs += AuthRoundTests.signs(output).count
      failures += output.filter { if case .fail = $0 { true } else { false } }
    }
    #expect(signs == 3)
    #expect(failures == [.fail("AUTH re-signed too often on this connection", forNow: true)])
    #expect(machine.phase == .failed(forNow: true))
    _ = machine.handle(.disconnected, now: .seconds(10))
    _ = machine.handle(.challenge("fresh"), now: .seconds(10))
    #expect(AuthRoundTests.signs(machine.handle(.refused, now: .seconds(10))) == ["fresh"])
  }

  @Test func theAttemptBoundIsConfiguredThroughTheSession() {
    let session = RelaySession(
      relay: Self.relay, account: AuthTests.account, policy: .keep, auth: AuthRoundTests.own,
      random: SeededRandom(seed: 1),
      authConfig: AuthConfig(maxSigningAttempts: 5))
    #expect(session.auth.maxSigningAttempts == 5)
    #expect(AuthConfig().maxSigningAttempts == 3)
  }
}
