import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// Direct messages on a relay the account takes them on, which may leave them out for a reader it does not know and say
/// nothing: once it sent a challenge, they are read after AUTH only (decision 0002, S3).
struct HeldMessagesTests {
  private static let relay = SessionTests.relay
  private static let wraps = Filter(kinds: [1059], tagValues: ["p": [SessionTests.account.publicKey.hex]])
  private static let posts = SessionTests.filter
  private static let challenge = SessionInput.received(.auth(challenge: "c"))

  private var session: RelaySession

  init() { session = Self.connected(takesMessages: true) }

  private static func connected(takesMessages: Bool) -> RelaySession {
    var session = RelaySession(
      relay: relay, account: SessionTests.account.publicKey, policy: .keep,
      auth: AuthContext(isOwnRelay: true, isMessageRelay: takesMessages, hasSigner: true),
      random: SeededRandom(seed: 1))
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    return session
  }

  private static func ask(_ name: String, _ filter: Filter) -> SessionInput {
    .submit(RequestSpec(id: RequestID(name), mode: .fetch, filters: [filter]))
  }

  private static func finished(_ commands: [SessionCommand]) -> [ChunkEnd] {
    commands.flatMap { command -> [ChunkEnd] in
      if case .finished(_, let outcome) = command { outcome.ends } else { [] }
    }
  }

  private mutating func send(_ input: SessionInput) -> [SessionCommand] { session.handle(input, now: .seconds(1)) }

  /// What was asked before the challenge is asked again, under a new id: the empty answer to the first question, still on
  /// its way, does not count. Posts are not held.
  @Test mutating func whatWasAskedBeforeTheChallengeIsAskedAgain() throws {
    #expect(
      SessionTests.sent(send(Self.ask("messages", Self.wraps))) == [
        .req(subscriptionID: "rc-f1", filters: [Self.wraps])
      ])
    #expect(
      SessionTests.sent(send(Self.ask("posts", Self.posts))) == [.req(subscriptionID: "rc-f2", filters: [Self.posts])])
    let challenged = send(Self.challenge)
    #expect(SessionTests.sent(challenged) == [.close(subscriptionID: "rc-f1")])
    let (attempt, event) = try #require(SessionTests.signed(challenged))
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f1", hints: nil)))).isEmpty)
    #expect(SessionTests.sent(send(.authSigned(attempt, event))) == [.auth(event)])
    #expect(SessionTests.sent(send(Self.ask("more", Self.wraps))).isEmpty, "nothing is asked while AUTH runs")
    let accepted = send(.received(.ok(eventID: event.id, accepted: true, reason: RelayReason(""))))
    #expect(
      SessionTests.sent(accepted) == [
        .req(subscriptionID: "rc-f3", filters: [Self.wraps]), .req(subscriptionID: "rc-f4", filters: [Self.wraps]),
      ])
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f3", hints: nil)))) == [.eose(hints: nil)])
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f2", hints: nil)))) == [.eose(hints: nil)])
    #expect(SessionTests.sent(send(Self.ask("later", Self.wraps))).count == 1, "the relay knows who reads")
  }

  /// AUTH fails: the relay is asked all the same, since it may hold nothing back, but its answer proves nothing. It stays
  /// a relay that can serve the account.
  @Test mutating func withoutAuthAnAnswerProvesNothing() throws {
    _ = send(Self.challenge)
    let asked = send(Self.ask("messages", Self.wraps))
    #expect(SessionTests.sent(asked).isEmpty)
    let (attempt, event) = try #require(SessionTests.signed(asked))
    _ = send(.authSigned(attempt, event))
    let refused = send(.received(.ok(eventID: event.id, accepted: false, reason: RelayReason("invalid: other url"))))
    #expect(SessionTests.sent(refused) == [.req(subscriptionID: "rc-f1", filters: [Self.wraps])])
    #expect(!refused.contains { if case .routeCannotServe = $0 { true } else { false } })
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f1", hints: nil)))) == [RequestMachine.unproven])
    #expect(SessionTests.sent(send(Self.ask("again", Self.wraps))).count == 1)
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f2", hints: nil)))) == [RequestMachine.unproven])
    _ = send(Self.ask("posts", Self.posts))
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f3", hints: nil)))) == [.eose(hints: nil)])
  }

  /// Everywhere else a challenge alone changes nothing, on the account's other relays too.
  @Test mutating func anotherRelayOfTheAccountIsAskedAtOnce() {
    session = Self.connected(takesMessages: false)
    _ = send(Self.challenge)
    let asked = send(Self.ask("messages", Self.wraps))
    #expect(SessionTests.sent(asked) == [.req(subscriptionID: "rc-f1", filters: [Self.wraps])])
    #expect(SessionTests.signed(asked) == nil)
    #expect(Self.finished(send(.received(.eose(subscriptionID: "rc-f1", hints: nil)))) == [.eose(hints: nil)])
  }
}
