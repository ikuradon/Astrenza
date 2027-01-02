import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import PushCore
import SignerCore
import SwiftUI
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// What waits for a signer that takes its time, and what ends the wait.
extension RemoteSignerAccountTests {
  /// Each upload is allowed by the signer, and Cancel ends the wait for that too. A permission that waited too long for
  /// its user would end during the upload, so another one is asked for.
  @Test func anUploadTheSignerHasToAllowCanBeStoppedAndNeverGetsAnOldPermission() async throws {
    let writer = try await writer()
    let server = backend.pictures.server
    backend.pictures.savePictureServer("pictures.example.com", of: Self.account)
    let model = ComposerModel(writer: writer, place: .newPost)
    await model.open()
    await model.addPictures(ComposerPicturesTests.picks(1))
    signer.answers { _ in .nothing }
    let posting = Task { await model.post() }
    await eventually { signer.asked.contains("sign_event") }
    #expect(model.pictures.isUploading)
    model.pictures.stopUpload()
    await posting.value
    #expect(!model.isPosted && !model.isPosting && model.problem == nil && model.pictures.items.count == 1)
    #expect(await sync.published.isEmpty)
    #expect(server.asked == 0)

    signer.answers { _ in .signs(after: .zero) }
    let now = Int64(Date.now.timeIntervalSince1970)
    var times = [now - 200, now]
    writer.clock = { times.isEmpty ? now : times.removeFirst() }
    await model.post()
    #expect(model.isPosted && server.uploads.count == 1)
    // The one that was stopped, two for the picture, and the post.
    #expect(signer.asked.filter { $0 == "sign_event" }.count == 4)
  }

  /// A relay hands out nothing before the signer signed who asks, and the signer's user did not say yes yet: the lists
  /// tell of it. A sheet does not, where it would look like the sheet's own work, and the settings are one.
  @Test func aRelayThatWaitsForTheSignerIsToldOfOverTheListsAlone() async throws {
    backend.timelineStore = FixtureEventStore([])
    try Self.connect(in: backend)
    (backend.accounts, backend.currentAccount) = ([Self.account], Self.account)
    let app = AppModel(backend: backend)
    await app.launch()
    let tabs = try #require(app.tabs)
    let remote = tabs.session.writer.remote
    let sync = try #require(tabs.session.writer.sync as? FakeSync)
    signer.answers { _ in .nothing }
    await eventually { await sync.signer != nil }
    let signer = try #require(await sync.signer)
    let signing = Task { try await signer.sign(EventDraft(kind: 22_242, content: "", createdAt: 1_700_000_000)) }
    await eventually { remote.relayWaits }
    #expect(!remote.isWaiting && !remote.wantsBanner)

    let list = try HomeLatePictureTests.window(
      showing: UIHostingController(rootView: Color.clear.writerBanner(tabs.session.writer, tellsOfRelays: true)))
    let settings = try HomeLatePictureTests.window(
      showing: UIHostingController(rootView: SettingsView(app: app, tabs: tabs)))
    defer { (list.isHidden, settings.isHidden) = (true, true) }
    await eventually { Self.turns(in: list) }
    settings.layoutIfNeeded()
    #expect(!Self.turns(in: settings))
    // What the user did is told of there.
    let save = Task { try await remote.whileWaiting { try await Task.sleep(for: .seconds(60)) } }
    await eventually { Self.turns(in: settings) }
    save.cancel()
    _ = await save.result

    signing.cancel()
    _ = await signing.result
    #expect(!remote.relayWaits)
  }

  /// The banner's turning wheel is in `view`.
  private static func turns(in view: UIView) -> Bool {
    view is UIActivityIndicatorView || view.subviews.contains(where: turns)
  }

  /// The next account shows at once, and the signer still has some seconds for the tap. Going back does not wait for one
  /// that says nothing.
  @Test func whatWasTappedRightBeforeASwitchIsStillSigned() async throws {
    backend.timelineStore = FixtureEventStore([Self.post])
    try Self.connect(in: backend)
    backend.accounts = [Self.account, FixtureData.account]
    backend.currentAccount = Self.account
    let model = AppModel(backend: backend)
    await model.launch()
    let writer = try #require(model.tabs?.session.writer)
    let sync = try #require(writer.sync as? FakeSync)
    signer.answers { _ in .signs(after: .seconds(1)) }
    let tap = Task { await writer.toggleReaction(to: Self.post.id) }
    await eventually { signer.asked.contains("sign_event") }
    await model.switchTo(FixtureData.account)
    #expect(model.tabs?.session.account == FixtureData.account)
    #expect(await sync.published.isEmpty)
    await tap.value
    #expect(await sync.published.map(\.kind) == [7])
    await eventually { !signer.hasConnections }

    await model.switchTo(Self.account)
    let again = try #require(model.tabs?.session.writer)
    signer.answers { _ in .nothing }
    let unsigned = Task { await again.toggleReaction(to: Self.post.id) }
    await eventually { signer.asked.filter { $0 == "sign_event" }.count == 2 }
    await model.switchTo(FixtureData.account)
    #expect(model.problem == nil)
    await model.switchTo(Self.account)
    await unsigned.value
    #expect(model.tabs?.session.account == Self.account)
    let name = try #require(model.accounts.first { $0.account == Self.account }).title
    #expect(model.problem == .notDone(.signer(.ended), account: name))
  }

  /// Its user said no to the mute list: they are not asked again each time they look at the app, only when they pull.
  @Test func aSignerThatRefusedTheMuteListIsAskedAgainOnlyAtAPull() async throws {
    let content = try FixtureData.writerKey.encryptNIP44(#"[["word","secret"]]"#, to: Self.account)
    let list = try FixtureData.writerKey.sign(
      EventDraft(kind: 10_000, content: content, tags: [], createdAt: 1_700_000_000))
    backend.timelineStore = FixtureEventStore([list])
    try Self.connect(in: backend)
    signer.reads(.refuses("no"))
    let session = try AccountSession(account: Self.account, backend: backend)
    await session.start()
    await eventually { session.mutes.isPrivatePartUnread }
    await session.mutes.appBecameActive()
    #expect(signer.asked.filter { $0 == "nip44_decrypt" }.count == 1)
    signer.reads(.signs(after: .zero))
    session.refreshMutes()
    await eventually { session.mutes.privateItems.map(\.value) == ["secret"] }
    #expect(!session.mutes.isPrivatePartUnread)
    await session.stop()
  }

  /// The list that a pull brings is read as soon as one relay sent it. Its user said no to that, and is not asked again
  /// when the last relay answered.
  @Test func aSignerThatRefusedTheListAPullBroughtIsNotAskedAgainByThatPull() async throws {
    func list(_ word: String, at time: Int64) throws -> Event {
      let content = try FixtureData.writerKey.encryptNIP44(#"[["word","\#(word)"]]"#, to: Self.account)
      return try FixtureData.writerKey.sign(EventDraft(kind: 10_000, content: content, tags: [], createdAt: time))
    }
    let (store, newer) = (FixtureEventStore([try list("old", at: 100)]), try list("newer", at: 200))
    backend.timelineStore = store
    try Self.connect(in: backend)
    signer.reads(.refuses("no"))
    let session = try AccountSession(account: Self.account, backend: backend)
    await session.start()
    await eventually { session.mutes.isPrivatePartUnread }
    let sync = try #require(session.writer.sync as? FakeSync)
    await sync.setMuteListAnswer(telling: [.stored([newer]), .ended(.complete)]) { store.add([newer]) }
    await session.askForOwnLists(isPull: true).value
    #expect(signer.asked.filter { $0 == "nip44_decrypt" }.count == 2)
    await session.stop()
  }

  /// A look for notifications never asks the signer, and must not tell of somebody muted there. Nor is the signer asked
  /// for the same list at every launch.
  @Test func whatTheSignerReadOfTheMuteListIsKept() async throws {
    let person = TestSigner(label: "signer-muted").publicKey
    let content = try FixtureData.writerKey.encryptNIP44(#"[["p","\#(person.hex)"]]"#, to: Self.account)
    let list = try FixtureData.writerKey.sign(
      EventDraft(kind: 10_000, content: content, tags: [], createdAt: 1_700_000_000))
    backend.timelineStore = FixtureEventStore([list])
    try Self.connect(in: backend)
    let look = AlertCheck(backend: backend, app: { nil }, now: { 1_700_000_100 })
    #expect(await look.mutes(of: Self.account).people.isEmpty)
    #expect(signer.asked.isEmpty)
    for _ in 1...2 {
      let session = try AccountSession(account: Self.account, backend: backend)
      await session.start()
      await eventually { session.mutes.isMuted(person) }
      await session.stop()
    }
    #expect(await look.mutes(of: Self.account).people == [person])
    #expect(signer.asked.filter { $0 == "nip44_decrypt" }.count == 1)
    // For whoever reads the file it is no text.
    let kept = try backend.records(for: Self.account).accountSettings(name: "mutes.private", account: Self.account)
    #expect(try #require(kept).range(of: Data(person.hex.utf8)) == nil)
  }

  /// Another app changed the list since, and the signer did not read that yet: a look and a push still know whom it muted
  /// before, or they would name just them on a locked screen.
  @Test(arguments: [false, true])
  func whoWasMutedPrivatelyStaysSoUntilTheSignerReadTheNewerList(refuses: Bool) async throws {
    let person = TestSigner(label: "signer-muted").publicKey
    func list(_ items: String, at time: Int64) throws -> Event {
      let content = try FixtureData.writerKey.encryptNIP44(items, to: Self.account)
      return try FixtureData.writerKey.sign(EventDraft(kind: 10_000, content: content, tags: [], createdAt: time))
    }
    let (store, server) = (
      FixtureEventStore([try list(#"[["p","\#(person.hex)"]]"#, at: 100)]), FixturePushServer(pause: .zero)
    )
    (backend.timelineStore, backend.push) = (store, server.parts())
    backend.currentAccount = Self.account
    try Self.connect(in: backend)
    let session = try AccountSession(account: Self.account, backend: backend)
    await session.start()
    await eventually { session.mutes.isMuted(person) }
    await session.stop()

    store.add([try list(#"[["p","\#(person.hex)"],["word","new"]]"#, at: 200)])
    signer.reads(refuses ? .refuses("no") : .nothing)
    let alerts = Alerts(
      backend: backend, center: FakeAlertCenter(), isInFront: { false }, now: { 1_700_000_100 })
    let app = AppModel(alerts: alerts)
    await app.launch()
    let mutes = try #require(app.tabs?.session.mutes)
    await eventually { mutes.lacksPrivatePart }
    #expect(mutes.privateItems.isEmpty)
    let look = AlertCheck(backend: backend, app: { app }, now: { 1_700_000_100 })
    #expect(await look.mutes(of: Self.account).people == [person])

    alerts.push.sign = { _, draft throws(WriteProblem) in
      do { return try FixtureData.writerKey.sign(draft) } catch { throw .notSigned }
    }
    server.phone = { alerts.push }
    alerts.push.choices = { _ in AlertChoices() }
    let place = PushServers.Place(server: try #require(PushOrigin("push.example.com")), account: Self.account)
    await alerts.push.read(place.server)
    await alerts.push.turnOn(place)
    await eventually { alerts.push.registration(at: place) != nil }
    await alerts.leaveNames()
    #expect(server.folder.names().accounts[Self.account]?.isMuted(person, at: 1_700_000_100) == true)
    await app.tabs?.session.stop()
  }

  /// The signer agreed while this app was behind it for too long: the screen says what to do, and its code still works.
  @Test func aCodeWithoutAnAnswerSaysToOpenTheSignerAgain() async throws {
    let pairing = SignerPairingModel(backend: backend)
    pairing.start()
    await eventually { signer.hasConnections }
    let address = try #require(pairing.address)
    #expect(!pairing.mayHaveMissedAnswer)
    pairing.moved(toBackground: true)
    pairing.moved(toBackground: false)
    #expect(pairing.mayHaveMissedAnswer && pairing.address == address)
    signer.scan(try #require(URL(string: address)))
    await eventually { pairing.isDone }
  }
}
