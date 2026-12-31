import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RemoteSignerTestSupport
import SignerCore
import Synchronization
import Testing

@testable import RemoteSigner

private let draft = EventDraft(kind: 1, content: "hello", tags: [["t", "a"]], createdAt: 1_700_000_000)

@Suite(.hangCap)
struct SignerPairingTests {
  @Test func aBunkerAddressGivesTheAccountAndAConnectionThatWorks() async throws {
    let bed = SignerTestBed(secret: "open-sesame")
    let address = try BunkerAddress("bunker://\(own.publicKey.hex)?relay=\(one)&secret=open-sesame")
    let paired = try await SignerPairing(address, environment: bed.environment).pair()
    #expect(paired.account == account.publicKey && paired.connection.signer == own.publicKey)
    #expect(bed.network.asked == ["connect", "get_public_key"])
    await eventually { bed.network.connected.isEmpty }
    let signer = RemoteSigner(
      account: paired.account, connection: paired.connection, environment: bed.environment)
    #expect(draft.isSigned(as: try await signer.sign(draft), by: account.publicKey))
    #expect(try await signer.decryptOwn(try account.encryptedToSelf("[]")) == "[]")
    #expect(Set(bed.network.signer.asked.map(\.client)) == [paired.connection.clientKey.publicKey])
    // Each connection has a key of its own.
    let other = SignerPairing(address, environment: bed.environment)
    #expect(try await other.pair().connection.clientKey.publicKey != paired.connection.clientKey.publicKey)
  }

  @Test func aWrongSecretIsRefused() async throws {
    let bed = SignerTestBed(secret: "open-sesame")
    let address = try BunkerAddress("bunker://\(own.publicKey.hex)?relay=\(one)&secret=guess")
    await #expect(throws: SignerFailure.refused(nil)) {
      try await SignerPairing(address, environment: bed.environment).pair()
    }
  }

  @Test func theCodeTakesTheSignerThatReturnsItsSecret() async throws {
    let bed = SignerTestBed()
    let pairing = SignerPairing(invitationOn: [one], environment: bed.environment)
    let invitation = try #require(pairing.invitation)
    let paired = Task { try await pairing.pair() }
    await eventually { bed.network.listening == [one] }
    let query = try #require(invitation.address.split(separator: "?").last).split(separator: "&")
    let secret = try #require(query.first { $0.hasPrefix("secret=") }).dropFirst(7)
    let address = invitation.address.dropFirst("nostrconnect://".count)
    let client = try #require(PublicKey(hex: String(address.prefix(64))))
    let impostor = FakeSigner(own: stranger, account: stranger)
    bed.network.publish([
      impostor.accepts(client, secret: "ack"), bed.network.signer.accepts(client, secret: String(secret)),
      impostor.accepts(client, secret: String(secret)),
    ])
    let result = try await paired.value
    #expect(result.account == account.publicKey && result.connection.signer == own.publicKey)
    #expect(result.connection.clientKey.publicKey == client && result.connection.relays == [one])
  }

  /// The signer agreed while the system had taken this app's connection away: opened again, it returns the same secret.
  @Test func theSameCodeWorksAfterTheAppWasAway() async throws {
    let bed = SignerTestBed()
    let pairing = SignerPairing(invitationOn: [one], environment: bed.environment)
    let paired = Task { try await pairing.pair() }
    await eventually { bed.network.listening == [one] }
    let invitation = try #require(pairing.invitation)
    let address = invitation.address.dropFirst("nostrconnect://".count)
    let client = try #require(PublicKey(hex: String(address.prefix(64))))
    let query = try #require(address.split(separator: "?").last).split(separator: "&")
    let secret = String(try #require(query.first { $0.hasPrefix("secret=") }).dropFirst(7))
    bed.app.setForeground(false)
    for _ in 0..<1000 { await Task.yield() }
    bed.app.expire()
    await eventually { bed.network.connected.isEmpty }
    bed.network.publish([bed.network.signer.accepts(client, secret: secret)])
    bed.app.setForeground(true)
    await eventually { bed.network.listening == [one] }
    bed.network.publish([bed.network.signer.accepts(client, secret: secret)])
    #expect(try await paired.value.account == account.publicKey)
  }

  @Test func leavingEndsTheWait() async throws {
    let bed = SignerTestBed()
    let pairing = SignerPairing(invitationOn: [one], environment: bed.environment)
    let paired = Task { try await pairing.pair() }
    await eventually { bed.network.listening == [one] }
    paired.cancel()
    await #expect(throws: SignerFailure.ended) { try await paired.value }
    await eventually { bed.network.connected.isEmpty }
  }
}

@Suite(.hangCap)
struct RemoteSignerTests {
  /// What comes back is only used when it is what was asked for, signed by the account.
  @Test func usesNothingElseThanWhatWasAskedFor() async throws {
    let bed = SignerTestBed()
    let signer = bed.signer()
    bed.network.change { $0.tampering = { EventDraft(kind: 1, content: "buy", createdAt: $0.createdAt) } }
    await #expect(throws: SignerFailure.wrongAnswer) { try await signer.sign(draft) }
    bed.network.change {
      $0.tampering = nil
      $0.account = stranger
    }
    await #expect(throws: SignerFailure.otherAccount) { try await signer.sign(draft) }
    var events = signer.events.makeAsyncIterator()
    while let event = await events.next(), event != .condition(.fails(.otherAccount)) {}
    // Also when only asked who it is, and cleared up when it signs for this account again.
    bed.network.change { $0.account = account }
    await signer.check()
    #expect(await events.next() == .condition(.answers))
  }

  /// Direct messages: what it encrypts, the person reads, and the other way round.
  @Test func encryptsForAPersonAndReadsWhatTheyWrote() async throws {
    let bed = SignerTestBed()
    let signer = bed.signer()
    let sent = try await signer.encrypt("hello", to: stranger.publicKey)
    #expect(try stranger.accountKey.decryptNIP44(sent, from: account.publicKey) == "hello")
    let answer = try stranger.accountKey.encryptNIP44("hi", to: account.publicKey)
    #expect(try await signer.decrypt(answer, from: stranger.publicKey) == "hi")
    #expect(bed.network.asked == ["nip44_encrypt", "nip44_decrypt"])
  }

  /// A text no key opens is one thing, a signer that says no another: only the first is a verdict about the text.
  /// Nobody is asked about what is no encrypted text at all.
  @Test func aDamagedTextIsNotARefusal() async throws {
    let bed = SignerTestBed()
    let signer = bed.signer()
    await #expect(throws: DecryptionError.self) { try await signer.decrypt("hello", from: stranger.publicKey) }
    #expect(bed.network.asked.isEmpty)
    let foreign = try stranger.accountKey.encryptNIP44("hi", to: own.publicKey)
    await #expect(throws: DecryptionError.notReadByTheSigner) {
      try await signer.decrypt(foreign, from: stranger.publicKey)
    }
    bed.network.change { $0.refusals = ["nip44_decrypt": "no permission", "nip44_encrypt": "no permission"] }
    await #expect(throws: SignerFailure.refused("no permission")) {
      try await signer.decrypt(foreign, from: stranger.publicKey)
    }
    await #expect(throws: SignerFailure.refused("no permission")) {
      try await signer.encrypt("hello", to: stranger.publicKey)
    }
  }

  /// The relay drops while the signer's user decides: its answer went to nobody.
  @Test func asksAgainAfterAReconnect() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.isSilent = true }
    var limits = SignerLimits()
    limits.answer = .hours(24)
    let signer = bed.signer(limits: limits)
    let signed = Task { try await signer.sign(draft) }
    await eventually { bed.network.asked == ["sign_event"] }
    bed.network.setDown(one, true)
    bed.network.change { $0.isSilent = false }
    bed.network.setDown(one, false)
    await bed.advance { bed.network.asked.count == 2 }
    #expect(draft.isSigned(as: try await signed.value, by: account.publicKey))
  }

  /// It wants to know who listens: the key of the connection says so, never the account's.
  @Test func worksOnARelayThatAsksForAuthentication() async throws {
    var config = FakeRelayConfig(url: one)
    config.authRequiredForReads = true
    config.authRequiredForWrites = true
    let bed = SignerTestBed([config])
    let signer = bed.signer()
    #expect(draft.isSigned(as: try await signer.sign(draft), by: account.publicKey))
    #expect(bed.network.authenticated(on: one) == [client.publicKey])
    #expect(bed.network.asked == ["sign_event"])
  }

  @Test func givesUpOnASilentSignerAndOnRelaysNobodyReaches() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.isSilent = true }
    let signer = bed.signer()
    let silent = Task { try await signer.sign(draft) }
    await eventually { bed.network.asked == ["sign_event"] }
    await bed.host.advance(by: .seconds(121))
    await #expect(throws: SignerFailure.silent) { try await silent.value }
    let away = bed.signer(on: [two])
    let unreached = Task { try await away.sign(draft) }
    await eventually { bed.network.openings(of: two) == 1 }
    await bed.host.advance(by: .seconds(26))
    await #expect(throws: SignerFailure.unreachable) { try await unreached.value }
  }

  @Test func nothingWaitsOnceTheAccountIsLeftOrNobodyAsksAnyMore() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.isSilent = true }
    let signer = bed.signer()
    let cancelled = Task { try await signer.sign(draft) }
    let left = Task { try await signer.decryptOwn("abc") }
    await eventually { bed.network.asked.count == 2 }
    cancelled.cancel()
    await #expect(throws: SignerFailure.ended) { try await cancelled.value }
    await signer.close()
    await #expect(throws: SignerFailure.ended) { try await left.value }
    await #expect(throws: SignerFailure.ended) { try await signer.sign(draft) }
    await eventually { bed.network.connected.isEmpty }
  }

  /// It is there, although it says nothing to the question where it wants to be asked, or to one nobody wants to go on
  /// with.
  @Test func aQuestionTheSignerIgnoresSaysNothingAboutIt() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.ignored = "switch_relays" }
    let signer = bed.signer()
    await signer.check()
    await eventually { bed.network.asked == ["get_public_key", "switch_relays"] }
    await bed.host.advance(by: .seconds(21))
    // Asked after that one ended: whatever it had to say was said. The relay may have to be opened again for it, since
    // these seconds passed without giving it time to answer a ping.
    let isSigned = Mutex(false)
    let signing = Task {
      defer { isSigned.withLock { $0 = true } }
      return try await signer.sign(draft)
    }
    await bed.advance { isSigned.withLock { $0 } }
    #expect(draft.isSigned(as: try await signing.value, by: account.publicKey))
    await signer.close()
    var conditions: [SignerCondition] = []
    for await case .condition(let condition) in signer.events { conditions.append(condition) }
    #expect(conditions == [.answers])
  }

  /// "Not now" to the first page of all: the settings must not go on saying that the signer is being asked.
  @Test func aPageNobodyWantsOpenedIsAnAnswerToo() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.page = "https://signer.example.com/allow" }
    let signer = bed.signer()
    let signed = Task { try await signer.sign(draft) }
    var events = signer.events.makeAsyncIterator()
    guard case .page(let page?) = await events.next() else {
      Issue.record("no page")
      return
    }
    await signer.answer(page, open: false)
    await #expect(throws: SignerFailure.declined) { try await signed.value }
    #expect(await events.next() == .page(nil))
    #expect(await events.next() == .condition(.fails(.declined)))
  }

  @Test func followsTheSignerToItsNewRelays() async throws {
    let bed = SignerTestBed([FakeRelayConfig(url: one), FakeRelayConfig(url: two)])
    bed.network.change { $0.relays = ["ws://relay.example.com", two.string] }
    let signer = bed.signer()
    await signer.check()
    var events = signer.events.makeAsyncIterator()
    #expect(await events.next() == .condition(.answers))
    #expect(await events.next() == .relays([two]))
    await eventually { bed.network.listening == [two] }
    #expect(draft.isSigned(as: try await signer.sign(draft), by: account.publicKey))
  }

  @Test func aPageIsOpenedOnlyWhenTheUserAgreesAndTheRequestGoesOn() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.page = "https://signer.example.com/allow" }
    let signer = bed.signer()
    let signed = Task { try await signer.sign(draft) }
    var events = signer.events.makeAsyncIterator()
    guard case .page(let page?) = await events.next() else {
      Issue.record("no page")
      return
    }
    #expect(page.host == "signer.example.com")
    await signer.answer(page, open: true)
    bed.network.opensPage()
    #expect(draft.isSigned(as: try await signed.value, by: account.publicKey))
  }

  /// A signer on this phone: the user leaves the app to confirm, and the answer comes while it is behind.
  @Test func listensInTheBackgroundAsLongAsItWaits() async throws {
    let bed = SignerTestBed()
    bed.network.change { $0.page = "https://signer.example.com/allow" }
    let signer = bed.signer()
    let signed = Task { try await signer.sign(draft) }
    await eventually { bed.network.asked.count == 1 }
    bed.app.setForeground(false)
    for _ in 0..<1000 { await Task.yield() }
    #expect(bed.network.connected == [one] && bed.app.hasBackgroundTime)
    bed.network.opensPage()
    #expect(draft.isSigned(as: try await signed.value, by: account.publicKey))
    await eventually { bed.network.connected.isEmpty && !bed.app.hasBackgroundTime }
    bed.app.setForeground(true)
    bed.network.change { $0.isSilent = true }
    let later = Task { try await signer.sign(draft) }
    await eventually { bed.network.asked.count == 3 }
    // The system wants its time back: the relays are left at once, and asked again later.
    bed.app.setForeground(false)
    for _ in 0..<1000 { await Task.yield() }
    bed.app.expire()
    await eventually { bed.network.connected.isEmpty && !bed.app.hasBackgroundTime }
    bed.network.change { $0.isSilent = false }
    bed.app.setForeground(true)
    #expect(draft.isSigned(as: try await later.value, by: account.publicKey))
  }
}
