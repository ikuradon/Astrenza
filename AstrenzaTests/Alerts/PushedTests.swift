import AlertCore
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import PushCore
import PushStore
import Testing
import TimelineSources
import UserNotifications

@testable import Astrenza

/// What the app and its notification extension leave each other (docs/spec.md, "Push servers").
@MainActor @Suite(.hangCap)
struct PushedTests {
  private static let now: Int64 = 1_800_000_000
  private static let registration = "c3Vic2NyaXB0aW9u"
  private let backend: FixtureAccountBackend
  private let server = FixturePushServer(pause: .zero)
  private let center = FakeAlertCenter()
  private let alerts: Alerts
  private let first: PublicKey
  private let second: PublicKey

  init() throws {
    backend = try #require(
      FixtureAccountBackend.fromLaunchArguments([FixtureAccountBackend.launchArgument, "account-writer-push"]))
    backend.push = server.parts()
    alerts = Alerts(backend: backend, center: center, isInFront: { false }, now: { Self.now })
    (first, second) = (backend.accounts[0], backend.accounts[1])
    for account in backend.accounts { _ = alerts.books.book(of: account, at: Self.now - 1_000) }
    alerts.push.choices = { _ in AlertChoices() }
    alerts.push.sign = { account, draft throws(WriteProblem) in
      let key = account == FixtureData.writerKey.publicKey ? FixtureData.writerKey : FixtureSigner.own
      do { return try key.sign(draft) } catch { throw .notSigned }
    }
    server.phone = { [weak alerts] in alerts?.push }
  }

  private func place(_ account: PublicKey) throws -> PushServers.Place {
    PushServers.Place(server: try #require(PushOrigin("push.example.com")), account: account)
  }

  private func turnOn(_ account: PublicKey) async throws {
    let place = try place(account)
    await alerts.push.read(place.server)
    await alerts.push.turnOn(place)
    await eventually { alerts.push.registration(at: place) != nil }
  }

  /// As the extension leaves them.
  private func pushed(_ shown: [(EventID, Int64)] = [], code: Bool = false) throws -> PushLog {
    let entries = shown.map {
      #"{"account":"\#(first.hex)","event":"\#($0.0.hex)","date":\#($0.1),"shownAt":\#($0.1)}"#
    }
    let codes =
      code
      ? #"{"server":"push.example.com","registration":"\#(Self.registration)","code":"code","cameAt":\#(Self.now)}"#
      : ""
    let json = #"{"shown":[\#(entries.joined(separator: ","))],"codes":[\#(codes)]}"#
    return try JSONDecoder().decode(PushLog.self, from: Data(json.utf8))
  }

  private func alert(_ number: Int, _ kind: AlertKind = .reply) throws -> Alert {
    let id = try #require(EventID(hex: String(repeating: "0", count: 62) + "\(10 + number)"))
    return Alert(
      account: first, kind: kind, event: id, person: second, name: "Somebody", post: id, text: nil, at: Self.now - 50)
  }

  // MARK: Names

  /// Written when the app is left, for the accounts a server may know and for nobody else.
  @Test func theExtensionKnowsWhoPeopleAre() async throws {
    await alerts.leaveNames()
    #expect(server.folder.names() == PushNames())
    try await turnOn(first)
    let (followed, other) = (FixtureData.key(7), FixtureData.key(8))
    let store = try #require(try backend.timelineStore(for: first) as? FixtureEventStore)
    store.add([
      try FixtureData.writerKey.sign(
        EventDraft(
          kind: 3, content: "", tags: [["p", followed.hex], ["p", other.hex], ["p", second.hex]],
          createdAt: Self.now - 9)),
      FixtureTimeline.event(
        author: 8, at: Self.now - 9, kind: 0, tags: [], content: #"{"name":"As others call them"}"#),
    ])
    let petnames = PetnamesModel(of: first, backend: backend)
    await petnames.load()
    #expect(petnames.give("My friend", to: followed))
    let mutes = MuteModel(account: first, source: AccountMutes(account: first, backend: backend), now: { Self.now })
    await mutes.load()
    try mutes.mute(.person, second.hex, for: .forGood)
    try mutes.mute(.person, other.hex, for: .sixHours)
    await alerts.leaveNames()
    let names = server.folder.names().accounts
    #expect(Set(names.keys) == [first])
    #expect(names[first]?.names[followed] == "My friend" && names[first]?.names[other] == "As others call them")
    // A mute ends at its second, also while the app stays closed.
    #expect([second, other].allSatisfy { names[first]?.isMuted($0, at: Self.now) == true })
    #expect([second, other].map { names[first]?.isMuted($0, at: Self.now + 7 * 3_600) } == [true, false])
    #expect(names[first]?.owner == (await backend.entry(for: first).title))

    server.folder.save(try pushed([(alert(1).event, Self.now)]))
    alerts.removed(first)
    #expect(server.folder.names().accounts.isEmpty && server.folder.pushed() == PushLog())
  }

  /// A locked iPhone does not give out whom the account muted privately: without those of the last time, a push would name
  /// just them on its screen. Whom it muted for everybody to see is known, and so is whom it does not mute any more.
  @Test func whoWasMutedPrivatelyStaysUntilTheListCanBeRead() async throws {
    try await turnOn(first)
    let (other, store) = (
      FixtureData.key(7), try #require(try backend.timelineStore(for: first) as? FixtureEventStore)
    )
    func list(_ content: String, at time: Int64) throws -> Event {
      try FixtureData.writerKey.sign(EventDraft(kind: 10_000, content: content, tags: [], createdAt: time))
    }
    server.folder.save(
      PushNames([
        first: PushNames.Account(owner: nil, people: [], muted: [second: .max, other: .max], privately: [second])
      ]))
    store.add([try list("what cannot be read now", at: Self.now - 9)])
    for _ in 1...2 {
      await alerts.leaveNames()
      let names = server.folder.names().accounts[first]
      #expect(names?.isMuted(second, at: Self.now) == true && names?.isMuted(other, at: Self.now) == false)
    }
    // Their mute is paused on this iPhone, and goes on again, without the list being read.
    let mutes = MuteModel(account: first, source: AccountMutes(account: first, backend: backend), now: { Self.now })
    await mutes.load()
    let item = MuteItem(kind: .person, value: second.hex)
    mutes.pause(item)
    await alerts.leaveNames()
    #expect(server.folder.names().accounts[first]?.isMuted(second, at: Self.now) == false)
    mutes.remove(item)
    await alerts.leaveNames()
    #expect(server.folder.names().accounts[first]?.isMuted(second, at: Self.now) == true)
    store.add([try list(try FixtureData.writerKey.encryptNIP44("[]", to: first), at: Self.now - 8)])
    await alerts.leaveNames()
    #expect(server.folder.names().accounts[first]?.isMuted(second, at: Self.now) == false)
  }

  /// The list cannot be read, and last time not everybody on it had room: whoever has a name only now could be one of
  /// those.
  @Test func nobodyGetsANameWhileSomeOfTheMutedAreNotKnown() async throws {
    try await turnOn(first)
    let (friend, new) = (FixtureData.key(7), FixtureData.key(8))
    let store = try #require(try backend.timelineStore(for: first) as? FixtureEventStore)
    store.add([
      try FixtureData.writerKey.sign(
        EventDraft(kind: 10_000, content: "what cannot be read now", tags: [], createdAt: Self.now - 9)),
      try FixtureData.writerKey.sign(
        EventDraft(
          kind: 3, content: "", tags: [["p", friend.hex], ["p", new.hex]], createdAt: Self.now - 9)),
      FixtureTimeline.event(author: 7, at: Self.now - 9, kind: 0, tags: [], content: #"{"name":"A friend"}"#),
      FixtureTimeline.event(author: 8, at: Self.now - 9, kind: 0, tags: [], content: #"{"name":"Somebody new"}"#),
    ])
    server.folder.save(
      PushNames([
        first: PushNames.Account(
          owner: nil, people: [(friend, "A friend")], muted: [second: .max], privately: [second], isCut: true)
      ]))
    await alerts.leaveNames()
    let names = try #require(server.folder.names().accounts[first])
    #expect(names.names[friend] == "A friend" && names.names[new] == nil && names.isCut)
    #expect([friend, new, second].map { names.isMuted($0, at: Self.now) } == [false, false, true])
    #expect([friend, new, second].map(names.mayBeMuted) == [false, true, false])
  }

  // MARK: Told once

  /// What a push showed is not told again. What came while the app was in front was not shown, and is.
  @Test func aLookIsSilentAboutWhatAPushShowed() async throws {
    try await turnOn(first)
    let (shown, hidden, new) = try (alert(1), alert(2), alert(3))
    server.folder.save(try pushed([(shown.event, Self.now - 5), (hidden.event, Self.now - 5)]))
    var link = AlertLink(account: first, post: hidden.event)
    (link.event, link.server) = (hidden.event, "push.example.com")
    alerts.pushCame(link)
    await alerts.tell([shown, hidden, new], of: first)
    #expect(center.cards.map(\.event) == [hidden.event, new.event])
    #expect(center.cards.count { $0.hasSound } == 1)
    #expect(alerts.books.book(of: first, at: Self.now)?.isAnnounced(shown.event) == true)
    // The extension hears of both.
    #expect(server.folder.told().told.entries.map(\.event) == [hidden.event, new.event])
    #expect(center.cards.first?.userInfo["event"] as? String == hidden.event.hex)
  }

  /// A push said only that something came, as too many are muted to know who is. The look tells of it, and the other goes.
  @Test func aLookTellsOfWhatAPushLeftOpen() async throws {
    try await turnOn(first)
    let (open, other) = try (alert(1), alert(2))
    center.pushes = [open, other].map { alert in
      ShownAlert(
        id: "push of \(alert.event.hex)", target: AlertCard.Target(account: first), date: alert.at,
        tellsOfActivity: false, event: alert.event)
    }
    await alerts.tell([open], of: first)
    #expect(center.cards.map(\.event) == [open.event] && center.cards.first?.hasSound == true)
    #expect(center.pushes.map(\.event) == [other.event])
  }

  // MARK: The code

  private func answersWaiting() throws {
    let answer: [String: Any] = [
      "id": Self.registration, "token": "token", "status": "pending_activation", "generation": 1,
      "preferences": [:] as [String: Any],
    ]
    server.instead["POST push.example.com/v1/subscriptions"] = PushAnswer(
      status: 201, body: try JSONSerialization.data(withJSONObject: answer))
  }

  private let activate = "POST push.example.com/v1/subscriptions/\(registration)/activate"

  /// A server that waits for its code gets it: while its page waits for it, and when the page was left long ago.
  @Test func theCodeGoesBackToTheServer() async throws {
    try answersWaiting()
    let place = try place(first)
    try await turnOn(first)
    await eventually { alerts.push.runs[place]?.machine.phase == .working(.activation) }
    server.folder.save(try pushed(code: true))
    var link = AlertLink(account: first)
    link.server = "push.example.com"
    alerts.pushCame(link)
    await eventually { alerts.push.registration(at: place)?.status == .active }
    #expect(server.asked.count { $0 == activate } == 1 && alerts.push.runs.isEmpty)
    // Once is enough.
    await alerts.appCame()
    #expect(server.asked.count { $0 == activate } == 1)
  }

  /// The server's first push can be quicker than its answer, so the code is here before anybody knows what it is for.
  @Test func aCodeThatComesBeforeTheAnswerGoesBackToo() async throws {
    try answersWaiting()
    let (place, log, sign) = (try place(first), try pushed(code: true), alerts.push.sign)
    alerts.push.sign = { account, draft throws(WriteProblem) in
      server.folder.save(log)
      guard let sign else { throw .notReady }
      return try await sign(account, draft)
    }
    try await turnOn(first)
    await eventually { alerts.push.registration(at: place)?.status == .active }
    #expect(server.asked.count { $0 == activate } == 1 && alerts.push.runs.isEmpty)
  }

  @Test func aLateCodeNeedsNoPageAndNoSignature() async throws {
    try answersWaiting()
    let place = try place(first)
    try await turnOn(first)
    await eventually { alerts.push.runs[place]?.machine.phase == .working(.activation) }
    alerts.push.stop(place)
    alerts.push.sign = nil
    server.folder.save(try pushed(code: true))
    await alerts.appCame()
    await eventually { alerts.push.registration(at: place)?.status == .active }
    #expect(server.asked.count { $0 == activate } == 1)
  }

  // MARK: What is shown

  @Test func everyPushHasItsWords() throws {
    let account = first
    func words(_ kind: AlertKind, _ name: String = "", satoshis: Int64 = 0) throws -> String {
      var alert = Alert(
        account: account, kind: kind, event: try alert(1).event, person: account, name: name, post: nil, text: nil,
        at: 0)
      alert.satoshis = satoshis
      return AlertWords(.news(AlertNotice(alert))).title
    }
    let nameless = try AlertKind.allCases.map { try words($0) }
    #expect(Set(nameless).count == AlertKind.allCases.count)
    #expect(try words(.reply) == "New reply" && words(.post) == "New post" && words(.message) == "New message")
    #expect(try words(.reaction, "Alice") == "Alice reacted to your post")
    #expect(
      try words(.zap, "Alice") == "Alice zapped you" && words(.zap, "Alice", satoshis: 21) == "Alice zapped you 21 sats"
    )
    #expect(AlertWords(.something).title == "New notification" && AlertWords(.more(8)).title == "8 more")
    #expect(AlertWords(.muted) == AlertWords(title: "Something from a person you muted"))
    #expect(AlertWords(.unsure) == AlertWords(.something))
    #expect(AlertWords(.ending(server: "push.example.com")).body.contains("push.example.com"))
  }

  /// Nothing the server sent is left in it, and a tap finds the account and its tab.
  @Test func theContentIsTheCardAlone() throws {
    let content = UNMutableNotificationContent()
    (content.userInfo, content.body) = (["wp": "sealed", "aps": [:] as [String: Any]], "New notification")
    var link = AlertLink(account: first, tab: .messages)
    (link.server, link.registration) = ("push.example.com", Self.registration)
    content.show(PushCard(.muted, link: link, owner: "Me"))
    #expect(Set(content.userInfo.keys) == ["account", "tab", "server", "registration"])
    #expect(AlertLink(content.userInfo) == link && content.subtitle == "Me" && content.body.isEmpty)
    #expect(content.interruptionLevel == .passive && content.sound == nil && content.threadIdentifier == first.hex)
    #expect(AlertCard.Target(link) == AlertCard.Target(account: first, tab: .messages))
    content.show(PushCard())
    #expect(content.title == "New notification" && content.userInfo.isEmpty)
  }

  /// The bridge names this key to iOS, for the case that the extension did not run.
  @Test func iOSFindsTheWordsTheBridgeNames() throws {
    let japanese = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
    #expect(japanese.localizedString(forKey: "New notification", value: "", table: nil) == "新しい通知があります")
    // The extension shows its own, from a bundle of its own.
    let plugins = try #require(Bundle.main.builtInPlugInsURL)
    let service = try #require(Bundle(url: plugins.appending(path: "NotificationService.appex")))
    let words = try #require(service.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
    #expect(words.localizedString(forKey: "New reply", value: "", table: nil) == "新しい返信が届きました")
    #expect(service.url(forResource: "PrivacyInfo", withExtension: "xcprivacy") != nil)
  }
}

// MARK: - The files

extension PushedTests {
  /// A push comes to a locked iPhone, so they can be read from the first unlock on, and are in no backup.
  @Test func theFilesAreReadableFromTheFirstUnlockOnAndInNoBackup() throws {
    let directory = URL.temporaryDirectory.appending(path: "Push \(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = PushFolder(directory)
    let names = PushNames([first: PushNames.Account(owner: "Me", people: [(second, "Alice")], muted: [second: .max])])
    folder.save(names)
    folder.note(told: [AlertLog.Entry(account: first, event: try alert(1).event, date: nil, shownAt: 5)])
    folder.save(try pushed([(alert(2).event, 5)]))
    #expect(folder.names() == names && folder.told().told.entries.count == 1)
    #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    #expect(Set(files.map(\.lastPathComponent)) == ["names.json", "told.json", "pushed.json"])
    #if !targetEnvironment(simulator)
      for file in files {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect(attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
      }
    #endif
    folder.keepOnly([second])
    #expect(folder.names().accounts.isEmpty && folder.told().told.entries.isEmpty)
    #expect(folder.pushed().shown.entries.isEmpty)
    folder.clear()
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).isEmpty)
  }
}
