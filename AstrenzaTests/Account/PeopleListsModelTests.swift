import AccountKeys
import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import SwiftUI
import Sync
import SyncCore
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The account's own lists of people (docs/spec.md, "Lists"): what the app writes to one.
@MainActor @Suite(.hangCap)
struct PeopleListsModelTests {
  nonisolated static let signer = TestSigner(label: "lists")
  nonisolated static let person = TestSigner(label: "lists-person").publicKey
  nonisolated static let listed = ListedPerson(id: person, name: "Ann")
  nonisolated static let address = EventCoordinate(kind: 30_000, pubkey: signer.publicKey, identifier: "a")

  let backend = FakeBackend()
  let sync = FakeSync()

  private static func list(_ people: [PublicKey], at time: Int64, title: String = "Friends") -> Event {
    signer.sign(
      createdAt: time, kind: 30_000, tags: [["d", "a"], ["title", title]] + people.map { ["p", $0.hex] }, content: "")
  }

  /// The lists themselves do not keep it.
  private func writer(holding events: [Event]) async throws -> AccountWriter {
    backend.timelineStore = FixtureEventStore(events)
    try backend.keys.save(Self.signer.accountKey, for: Self.signer.publicKey)
    let writer = AccountWriter(
      account: Self.signer.publicKey, activity: OwnActivityModel(account: Self.signer.publicKey), backend: backend,
      now: { 1_700_000_100 })
    await writer.attach(sync)
    await writer.lists.open()
    return writer
  }

  /// Another app wrote a newer version than the one on this device: that is what the change goes on from. One whose
  /// newest version nobody knows is not touched.
  @Test func aChangeGoesOnFromTheNewestVersion() async throws {
    let other = TestSigner(label: "lists-other").publicKey
    let writer = try await writer(holding: [Self.list([], at: 1_600_000_000)])
    let list = try #require(writer.lists.lists.first)
    let silent = RelayURL("wss://silent.example.com")
    await sync.setNewest(Self.address, .unknown(silent: [silent]))
    await writer.lists.put(Self.listed, on: list, true)
    #expect(writer.lists.problem == .listUnknown(silent: [silent]))
    #expect(await sync.published.isEmpty)

    await sync.setNewest(Self.address, .newest(Self.list([other], at: 1_700_000_000, title: "Good friends")))
    await writer.lists.put(Self.listed, on: list, true)
    #expect(writer.lists.problem == nil && writer.lists.changing.isEmpty)
    let written = try #require(await sync.published.first.flatMap(PeopleList.init(event:)))
    #expect(written.people == [other, Self.person] && written.title == "Good friends")

    await sync.setNewest(Self.address, .none)
    await writer.lists.put(Self.listed, on: list, false)
    #expect(writer.lists.problem == .listGone)
    #expect(await sync.published.count == 1)
  }

  /// Whoever is taken off can be put back for a while, on top of what another phone wrote meanwhile.
  @Test func aRemovalIsTakenBackOnTopOfTheNewestVersion() async throws {
    let other = TestSigner(label: "lists-other").publicKey
    let stored = Self.list([Self.person], at: 1_600_000_000)
    let writer = try await writer(holding: [stored])
    let list = try #require(writer.lists.lists.first)
    await sync.setNewest(Self.address, .newest(stored))
    await writer.lists.put(Self.listed, on: list, false)
    let offer = try #require(writer.undo.offer(on: .lists))
    #expect(writer.undo.offer(on: .mutes) == nil)
    #expect(await sync.published.map { PeopleList(event: $0)?.people } == [[]])

    await sync.setNewest(Self.address, .newest(Self.list([other], at: 1_700_000_050, title: "Good friends")))
    await writer.undo.take(offer)
    await writer.undo.take(offer)
    let back = try #require(await sync.published.last.flatMap(PeopleList.init(event:)))
    #expect(back.title == "Good friends" && Set(back.people) == [other, Self.person])
    #expect(await sync.published.count == 2 && writer.undo.offer(on: .lists) == nil)
  }

  /// A change after it ends the offer, and whoever could not be taken off is there again, without one.
  @Test func anOfferEndsWithTheNextChange() async throws {
    let stored = Self.list([Self.person], at: 1_600_000_000)
    let writer = try await writer(holding: [stored])
    let list = try #require(writer.lists.lists.first)
    await sync.setNewest(Self.address, .newest(stored))
    await writer.lists.put(Self.listed, on: list, false)
    #expect(writer.undo.offer(on: .lists) != nil)
    await sync.setNewest(Self.address, .unknown(silent: [RelayURL("wss://silent.example.com")]))
    await writer.lists.put(Self.listed, on: list, false)
    #expect(writer.undo.offer(on: .lists) == nil && writer.lists.people(on: list) == [Self.person])
    #expect(await sync.published.count == 1)
  }

  @Test func aNewListTakesNoOthersPlaceAndNoKeyIsItsName() async throws {
    let writer = try await writer(holding: [])
    #expect(await writer.lists.make(titled: "nsec1" + String(repeating: "q", count: 58)) == false)
    #expect(await writer.lists.make(titled: " Friends ", with: [Self.person]))
    #expect(await writer.lists.make(titled: "Friends"))
    let made = await sync.published.compactMap(PeopleList.init(event:))
    #expect(made.map(\.title) == ["Friends", "Friends"] && made.map(\.people) == [[Self.person], []])
    #expect(Set(made.map(\.address)).count == 2)
  }

  /// The rows that say how the question goes come and go with it: that neither ends it nor asks it again, and it is asked
  /// too when lists are here already.
  @Test(arguments: [false, true]) func theFormOfANewTimelineAsksForTheListsOnce(hasList: Bool) async throws {
    let writer = try await writer(holding: hasList ? [Self.list([], at: 1_600_000_000)] : [])
    let timelines = TimelinesModel(account: Self.signer.publicKey, store: backend.userTimelines, lists: writer.lists)
    let before = await sync.listQuestions
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(
      rootView: NavigationStack { TimelineForm(timelines: timelines, from: .list) })
    window.isHidden = false
    defer { window.isHidden = true }
    let latest = ContinuousClock.now + .seconds(10)
    while await sync.listQuestions == before, .now < latest { try await Task.sleep(for: .milliseconds(20)) }
    // Ten questions fit into this.
    try await Task.sleep(for: .seconds(1))
    #expect(await sync.listQuestions == before + 1)
    #expect(!writer.lists.isAsking && !writer.lists.isUnsure)
  }

  /// The timelines of a deleted list go with it, whatever their conditions; the others stay. All stay while the list
  /// could not be deleted.
  @Test func aDeletedListTakesItsTimelinesAlong() async throws {
    let stored = Self.list([Self.person], at: 1_600_000_000)
    let writer = try await writer(holding: [stored])
    let list = try #require(writer.lists.lists.first)
    let timelines = TimelinesModel(account: Self.signer.publicKey, store: backend.userTimelines)
    timelines.add(.own(.list(Self.address)))
    timelines.add(.own(.list(Self.address), HomeCondition(.media)))
    timelines.add(.own(.hashtag("nostr")))
    timelines.show(timelines.listed.first?.id)
    let before = timelines.listed
    await sync.setNewest(Self.address, .unknown(silent: [RelayURL("wss://silent.example.com")]))
    #expect(await writer.lists.delete(list, with: timelines) == false)
    #expect(await sync.published.isEmpty)
    #expect(timelines.listed == before && timelines.shown != nil)

    await sync.setNewest(Self.address, .newest(stored))
    #expect(await writer.lists.delete(list, with: timelines))
    let deletion = try #require(await sync.published.first)
    #expect(deletion.kind == 5 && deletion.tags(named: "a").map(\.value) == [Self.address.description])
    #expect(timelines.listed.map(\.subject) == [.hashtag("nostr")] && timelines.shown == nil)
  }
}
