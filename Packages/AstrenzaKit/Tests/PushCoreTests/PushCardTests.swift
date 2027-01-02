import AlertCore
import Crypto
import Foundation
import NostrKit
import NostrTestSupport
import Testing

@testable import PushCore

/// What the extension makes of a push.
struct PushCardTests {
  private static let now: Int64 = 1_764_720_000
  private let servers: [PushRecord]
  private let me: PublicKey
  private let sender: PublicKey

  init() throws {
    let keys = try PushFixtures.read("keys")
    let me = try #require(keys["recipient"]?.text.flatMap(PublicKey.init(hex:)))
    (self.me, servers) = (
      me,
      try #require(keys["gateways"]?.list).map { server in
        let pair = try #require(server["private_key"]?.text.flatMap(Base64URL.decode))
        let secret = try #require(server["auth"]?.text.flatMap(Base64URL.decode))
        var record = PushRecord(
          server: try #require(server["origin"]?.text.flatMap(PushOrigin.init)),
          keys: try #require(PushKeys(pair: pair, secret: secret)))
        var registration = PushRegistration()
        registration.id = server["sub"]?.text
        record.take(.registration(registration, me))
        return record
      }
    )
    sender = try #require(
      try PushFixtures.read("pushes").list?.compactMap { $0["payload"]?["from"]?.text }.first
        .flatMap(PublicKey.init(hex:)))
  }

  private func reader(
    _ names: PushNames = PushNames(), told: AppAlertLog = AppAlertLog(), shown: AlertLog = AlertLog()
  ) -> PushReader { PushReader(records: servers, names: names, told: told, shown: shown, now: Self.now) }

  /// As the bridge hands on what the protocol's example of this name holds.
  private func sealed(_ name: String) throws -> String {
    let push = try #require(try PushFixtures.read("pushes").list?.first { $0["name"]?.text == name })
    return try #require(push["apns"]?["wp"]?.text)
  }

  /// What a server could have written otherwise.
  private func seal(_ payload: PushJSON, for place: Int = 0) throws -> String {
    try Self.seal(payload.data, for: servers[place].keys).base64EncodedString()
  }

  private func payload(_ change: [String: PushJSON]) -> PushJSON {
    let usual: [String: PushJSON] = [
      "v": .number(1), "to": .text(me.hex), "sub": .text(servers[0].registrations[me]?.id ?? ""),
      "id": .text(String(repeating: "d", count: 64)), "category": "reply", "created_at": .number(Self.now - 10),
      "from": .text(sender.hex), "preview": "Hello",
    ]
    return .object(usual.merging(change) { $1 }.filter { $0.value != .null })
  }

  private func news(_ card: PushCard) -> Alert? {
    if case .news(let notice) = card.words { notice.newest } else { nil }
  }

  // MARK: The seal

  /// RFC 8291, section 5.
  @Test func opensTheExampleOfTheStandard() throws {
    let pair = try #require(Base64URL.decode("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"))
    let secret = try #require(Base64URL.decode("BTBZMqHH6r4Tts7J_aSIgg"))
    let keys = try #require(PushKeys(pair: pair, secret: secret))
    let body = try #require(
      Base64URL.decode(
        "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A"
          + "_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"))
    #expect(keys.open(body) == Data("When I grow up, I want to be a watermelon".utf8))
  }

  /// Cut, changed, too long, for other keys or no push at all: something came, and no more is said or noted.
  @Test func whatCannotBeOpenedSaysNothing() throws {
    let good = try #require(Data(base64Encoded: try sealed("reply with name and text")))
    var changed = good
    changed[changed.endIndex - 20] ^= 1
    let stranger = try Self.seal(payload([:]).data, for: PushKeys())
    let long = try Self.seal(Data(repeating: 32, count: 5_000), for: servers[0].keys)
    var bodies: [String?] = [changed, stranger, long, good + good].map { $0.base64EncodedString() }
    bodies += stride(from: 0, to: good.count, by: 41).map { good.prefix($0).base64EncodedString() }
    bodies += [nil, "", "no base64", String(repeating: "A", count: 100_000)]
    for body in bodies { #expect(reader().card(for: body) == PushCard()) }
    for plain in ["", "[]", "{}", #"{"v":1,"to":"me","sub":"x"}"#] {
      let body = try Self.seal(Data(plain.utf8), for: servers[0].keys).base64EncodedString()
      #expect(reader().card(for: body) == PushCard(), "\(plain)")
    }
  }

  // MARK: What is said

  @Test func everyPushOfTheProtocolHasItsWords() throws {
    let cards = try ["activation", "expiring", "wake with a number", "test", "test from another gateway"]
      .map { reader().card(for: try sealed($0)) }
    #expect(
      cards.map(\.words) == [.activation, .ending(server: "push.example.com"), .more(4), .test, .test])
    #expect(cards[0].code?.code == "Zm9vYmFyYmF6" && cards[0].code?.server == "push.example.com")
    #expect(cards.map { $0.link?.server } == Array(repeating: "push.example.com", count: 4) + ["push.example.net"])
    #expect(cards.allSatisfy { $0.link?.account == me && $0.shown == nil })

    let named = reader().card(for: try sealed("reply with name and text"))
    let reply = try #require(news(named))
    #expect(reply.kind == .reply && reply.text == .text("Thanks, that fixed it!"))
    #expect(reply.name == AlertReader.shortKey(of: sender))
    #expect(named.link?.post == reply.event && named.link?.date == 1_764_719_990 && named.hasSound)
    let bare = reader().card(for: try sealed("reply without name and text"))
    #expect(news(bare)?.name == "" && news(bare)?.text == nil && bare.link?.post != nil)

    let message = reader().card(for: try sealed("message"))
    #expect(news(message)?.kind == .message && message.link?.tab == .messages)
    #expect(message.link?.event == message.shown?.event && message.link?.post == nil && message.link?.date == nil)
    let later = reader().card(for: try sealed("a version this app does not know"))
    #expect(later.words == .something && later.link?.account == me && later.shown == nil)
  }

  /// Mentions can show only what people wrote, and then takes only that out of the notification centre.
  @Test func itSaysWhetherSomebodyWroteIt() throws {
    for kind in ["reply", "mention", "quote", "reaction", "repost", "zap"] {
      let link = try #require(reader().card(for: try seal(payload(["category": .text(kind)]))).link)
      #expect(link.isActivity == ["reaction", "repost", "zap"].contains(kind), "\(kind)")
      #expect(AlertLink(link.info) == link)
    }
  }

  /// Words, names and dates are a stranger's.
  @Test func aServersWordsAreTakenForWords() throws {
    let text = reader().card(
      for: try seal(payload(["preview": "one\n\u{202E}two\u{0000}", "created_at": .number(.max)])))
    #expect(news(text)?.text == .text("one two") && text.link?.date == Self.now && text.shown?.date == Self.now)
    let zap = reader().card(for: try seal(payload(["category": "zap", "amount": .number(.max)])))
    #expect(news(zap)?.satoshis == 2_100_000_000_000_000 && zap.link?.post == nil)
    // Nothing of a message is to be known, and a server that says more is not listened to.
    let message = reader().card(for: try seal(payload(["category": "dm"])))
    #expect(news(message)?.text == nil && news(message)?.name == "" && message.owner == nil)
    let odd: [[String: PushJSON]] = [
      ["category": "badge"], ["category": .null], ["id": "short"], ["id": .null], ["activation": .number(1)],
    ]
    for change in odd { #expect(reader().card(for: try seal(payload(change))).words == .something) }
    #expect(reader().card(for: try seal(payload(["wake": true, "count": .number(-1)]))).words == .something)
  }

  /// A name is the one the app shows, and somebody muted has none, nor words, nor a sound.
  @Test func namesAndMutesAreTheAccounts() throws {
    let reply = try sealed("reply with name and text")
    let known = PushNames([me: PushNames.Account(owner: "Me", people: [(sender, "Alice")], muted: [:])])
    let card = reader(known).card(for: reply)
    #expect(news(card)?.name == "Alice" && card.owner == "Me")
    func muted(until end: Int64, for account: PublicKey) -> PushNames {
      PushNames([account: PushNames.Account(owner: nil, people: [(sender, "Alice")], muted: [sender: end])])
    }
    for end in [.max, Self.now + 1] {
      let quiet = reader(muted(until: end, for: me)).card(for: reply)
      #expect(quiet.words == .muted && quiet.isPassive && !quiet.hasSound && quiet.link?.post == nil)
    }
    // The mute ended, and nobody opened the app since.
    let ended = reader(muted(until: Self.now, for: me)).card(for: reply)
    #expect(news(ended)?.name == "Alice" && news(ended)?.text != nil && ended.hasSound)
    // As another account has it, it says nothing.
    let others = muted(until: .max, for: sender)
    #expect(news(reader(others).card(for: reply))?.name == AlertReader.shortKey(of: sender))
  }

  /// A server speaks only for what is registered there: not for another account, and not for another registration.
  @Test func aPushWithoutItsRegistrationSaysNothing() throws {
    let elsewhere = try seal(payload([:]), for: 1)
    let another = try seal(payload(["to": .text(sender.hex)]))
    for body in [elsewhere, another] { #expect(reader().card(for: body) == PushCard()) }
    // A code may be quicker than the answer that names the registration.
    let early = reader().card(for: try seal(payload(["sub": "bmV3", "activation": "code"])))
    #expect(early.words == .something && early.link == nil && early.code?.registration == "bmV3")
  }

  /// The extension may not grow with the accounts: iOS would end it, and every push would only say that something came.
  @Test func manyAccountsShareTheRoomForNames() throws {
    #expect([1, 3, 4, 10, 5_000].map(PushNames.limit) == [1_000, 1_000, 750, 300, 0])
    let keys = try people(50)
    let account = PushNames.Account(owner: nil, people: keys.map { ($0, "Somebody") }, muted: [:], limit: 10)
    #expect(Set(account.names.keys) == Set(keys.prefix(10)) && !account.isCut)
  }

  private func people(_ count: Int) throws -> [PublicKey] {
    try (0..<count).map { try #require(PublicKey(hex: String(repeating: "0", count: 59) + "\(10_000 + $0)")) }
  }

  /// A list with more people than there is room for: nobody it may have left out is named, and who is known still is. It
  /// does not call them muted, and leaves it to the next look to tell of them, which knows.
  @Test func aLongListOfMutesNamesNobodyItLeftOut() throws {
    let (reply, keys) = (try sealed("reply with name and text"), try people(55))
    // The sender comes last by key, and has a name.
    for (names, count) in [([(sender, "Alice")], 50), ([], 55)] {
      let muted = Dictionary(uniqueKeysWithValues: keys.prefix(count).map { ($0, Int64.max) })
      let account = PushNames.Account(
        owner: nil, people: names, muted: muted.merging([sender: .max]) { $1 }, privately: [sender], limit: 10)
      #expect(account.isCut && account.muted.count == 50 && account.privately.all == [sender])
      let kept = try JSONDecoder().decode(PushNames.self, from: JSONEncoder().encode(PushNames([me: account])))
      #expect(kept == PushNames([me: account]))
      let card = reader(kept).card(for: reply)
      let isKnown = !names.isEmpty
      #expect(card.words == (isKnown ? .muted : .unsure) && (card.shown != nil) == isKnown)
      #expect(!card.hasSound && card.isPassive && card.link?.post == nil)
      // A look told of it before, so they are not muted: this takes its place and says no less.
      var told = AppAlertLog()
      told.told.note(AlertLog.Entry(account: me, event: try #require(card.link?.event), date: nil, shownAt: Self.now))
      let after = reader(kept, told: told).card(for: reply)
      #expect(news(after)?.kind == (isKnown ? nil : .reply) && !after.hasSound)
      // Who wrote a message is never known, and it comes as ever.
      #expect(news(reader(kept).card(for: try sealed("message")))?.kind == .message)
    }
    // Somebody it does not mute is told of by name, and everybody is where all of them had room.
    let friend = PushNames.Account(
      owner: nil, people: [(sender, "Alice")], muted: Dictionary(uniqueKeysWithValues: keys.map { ($0, .max) }),
      limit: 10)
    #expect(friend.isCut && news(reader(PushNames([me: friend])).card(for: reply))?.name == "Alice")
    let whole = PushNames.Account(
      owner: nil, people: [], muted: Dictionary(uniqueKeysWithValues: keys.map { ($0, .max) }))
    #expect(!whole.isCut && keys.allSatisfy { whole.isMuted($0, at: Self.now) })
    #expect(news(reader(PushNames([me: whole])).card(for: reply))?.text != nil)
  }

  // MARK: Told once

  private enum Teller: CaseIterable { case first, second, look }

  /// The same reply by two servers and by the app's own look, in every order: one sound, one place.
  @Test func theSameThingRingsOnce() throws {
    let bodies = try [0, 1].map { place in
      try seal(payload(["sub": .text(servers[place].registrations[me]?.id ?? "")]), for: place)
    }
    let id = try #require(EventID(hex: String(repeating: "d", count: 64)))
    for first in Teller.allCases {
      for second in Teller.allCases where second != first {
        var (told, log, book) = (AppAlertLog(), PushLog(), AlertBook())
        var centre: [AlertLink?] = []
        var sounds = 0
        for teller in [first, second] + Teller.allCases.filter({ $0 != first && $0 != second }) {
          if teller == .look {
            book.announce(told.unhidden(log.shown), at: Self.now)
            guard !book.isAnnounced(id) else { continue }
            told.told.note(AlertLog.Entry(account: me, event: id, date: Self.now - 10, shownAt: Self.now))
            var link = AlertLink(account: me, post: id)
            link.event = id
            centre.append(link)
            sounds += 1
          } else {
            let reader = PushReader(
              records: servers, names: PushNames(), told: told, shown: log.shown, now: Self.now)
            var card = reader.card(for: bodies[teller == .first ? 0 : 1])
            for place in card.takePlaces(among: centre).reversed() { centre.remove(at: place) }
            centre.append(card.link)
            log.note(card, at: Self.now)
            if card.hasSound { sounds += 1 }
          }
        }
        #expect(sounds == 1 && centre.count == 1, "\(first), then \(second)")
      }
    }
  }

  /// In front of the app nothing is shown: what came there still has to be told.
  @Test func whatCameInFrontOfTheAppIsNotTold() throws {
    let card = reader().card(for: try seal(payload([:])))
    let entry = try #require(card.shown)
    var (log, app) = (PushLog(), AppAlertLog())
    log.note(card, at: Self.now)
    app.hidden.note(entry)
    #expect(app.unhidden(log.shown).isEmpty)
    #expect(reader(told: app, shown: log.shown).card(for: try seal(payload([:]))).hasSound)
    // Another server brings it a little later, with the app away.
    log.note(
      PushReader(records: servers, names: PushNames(), told: app, shown: log.shown, now: Self.now + 5)
        .card(for: try seal(payload([:]))), at: Self.now + 5)
    #expect(app.unhidden(log.shown).map(\.event) == [entry.event])
  }

  /// Messages have one place, and each new one still makes its sound.
  @Test func messagesAreOne() throws {
    let messages = try ["a", "b"].map {
      reader().card(for: try seal(payload(["category": "dm", "id": .text(String(repeating: $0, count: 64))])))
    }
    var second = messages[1]
    let reply = reader().card(for: try seal(payload([:])))
    #expect(second.takePlaces(among: [reply.link, messages[0].link, nil]) == [1] && second.hasSound)
  }

  @Test func whatIsLeftForTheAppHasAnEnd() throws {
    var log = PushLog()
    for number in 0..<600 {
      let id = String(repeating: "0", count: 60) + String(1_000 + number)
      log.note(reader().card(for: try seal(payload(["id": .text(id)]))), at: Self.now)
    }
    log.note(reader().card(for: try sealed("activation")), at: Self.now)
    log.note(reader().card(for: try sealed("activation")), at: Self.now)
    let kept = try JSONDecoder().decode(PushLog.self, from: JSONEncoder().encode(log))
    #expect(kept == log && kept.shown.entries.count == 500 && kept.codes.count == 1)
    #expect(!"\(kept.codes)".contains("Zm9vYmFyYmF6"))
    #expect(log.codes(at: Self.now).count == 1 && log.codes(at: Self.now + 90_000).isEmpty)
    log.note(PushCard(), at: Self.now + 90_000)
    #expect(log.codes.isEmpty)
  }
}

extension PushCardTests {
  /// As a push server does it (RFC 8291).
  private static func seal(_ plain: Data, for keys: PushKeys) throws -> Data {
    let pair = P256.KeyAgreement.PrivateKey()
    let (salt, sender) = (PushRandom.bytes(16), pair.publicKey.x963Representation)
    let shared = try pair.sharedSecretFromKeyAgreement(with: keys.pair.publicKey)
    let material = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: keys.secret,
      sharedInfo: Data("WebPush: info\0".utf8) + keys.pair.publicKey.x963Representation + sender, outputByteCount: 32)
    func derived(_ purpose: String, _ count: Int) -> SymmetricKey {
      HKDF<SHA256>.deriveKey(
        inputKeyMaterial: material, salt: salt, info: Data("Content-Encoding: \(purpose)\0".utf8),
        outputByteCount: count)
    }
    let nonce = try AES.GCM.Nonce(data: derived("nonce", 12).withUnsafeBytes { Data($0) })
    let box = try AES.GCM.seal(plain + [2, 0, 0], using: derived("aes128gcm", 16), nonce: nonce)
    return salt + [0, 0, 255, 255, UInt8(sender.count)] + sender + box.ciphertext + box.tag
  }
}
