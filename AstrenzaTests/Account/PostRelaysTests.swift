import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SwiftUI
import Sync
import SyncCore
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

extension FakeSync {
  func check(_ id: EventID, on relay: RelayURL) -> PostCheck? { checks[relay] }
  func broadcast(_ id: EventID, to relays: [RelayURL]) throws {
    if let broadcastRefusal { throw broadcastRefusal }
    broadcasts.append(relays)
  }
  func refusesBroadcasts(_ refusal: PublishError) { broadcastRefusal = refusal }
  func answersChecks(_ answers: [RelayURL: PostCheck]) { checks = answers }
  func writes(to relays: [RelayURL]) { ownRelays = relays }
}

/// How a post went out, on its menu button and on its page of relays (docs/spec.md, "How a post went out").
@MainActor
struct PostRelaysTests {
  private static let signer = TestSigner(label: "relays")
  private static let account = signer.publicKey
  private static let author = TestSigner(label: "relays-author")
  private static let post = author.sign(createdAt: 1_700_000_000, kind: 1, content: "a post")
  private static let (one, two, three) = (
    RelayURL("wss://one.example.com"), RelayURL("wss://two.example.com"), RelayURL("wss://three.example.com")
  )

  private let sync = FakeSync()

  private func item(_ relays: [OutboxRelay], broadcast: Bool = false) -> [EventID: OutboxItem] {
    let entry = OutboxEntry(
      event: Self.post, createdAt: 1, relays: relays, isPlanned: true, account: Self.account, isBroadcast: broadcast)
    return [Self.post.id: OutboxItem(entry)]
  }

  private func delivery(_ relays: [OutboxRelay]) -> [EventID: Delivery] {
    [Self.post.id: Delivery(id: Self.post.id, relays: relays, endedAt: 1)]
  }

  private func model(_ post: Event = post, known: [EventID: Delivery] = [:]) async -> PostRelaysModel {
    let backend = FakeBackend()
    backend.timelineStore = FixtureEventStore([post])
    let writer = AccountWriter(
      account: Self.account, activity: OwnActivityModel(account: Self.account), backend: backend)
    await writer.attach(sync)
    writer.follow([:], known)
    let model = PostRelaysModel(post: post.id, writer: writer)
    await model.open()
    return model
  }

  // MARK: The ring

  @Test func theRingCountsThenACheckStandsForAMoment() async {
    let deliveries = PostDeliveries(moment: .milliseconds(1))
    var posts: PostDelivery? { deliveries.posts[Self.post.id] }
    deliveries.follow(item([OutboxRelay(relay: Self.one, progress: .taken), OutboxRelay(relay: Self.two)]), [:])
    #expect(posts?.stage == .underWay && posts?.taken == 1 && posts?.relays.count == 2)
    let all = [Self.one, Self.two].map { OutboxRelay(relay: $0, progress: .taken) }
    deliveries.follow([:], delivery(all))
    #expect(posts?.stage == .arrived)
    await eventually { posts?.stage == .ended }
    #expect(posts?.share == 1)
  }

  /// A check would say that all is well.
  @Test func aPostSomeRelaysRefusedKeepsItsShareWithoutACheck() {
    let deliveries = PostDeliveries()
    let relays = [
      OutboxRelay(relay: Self.one, progress: .taken), OutboxRelay(relay: Self.two, progress: .refused, reason: "no"),
    ]
    deliveries.follow(item([relays[0], OutboxRelay(relay: Self.two)]), [:])
    deliveries.follow([:], delivery(relays))
    #expect(deliveries.posts[Self.post.id] == PostDelivery(relays: relays, stage: .ended))
    #expect(deliveries.posts[Self.post.id]?.share == 0.5)
  }

  /// What was over at the launch is not news, and a relay tried again for days keeps no ring turning.
  @Test func nothingIsCelebratedLate() {
    let deliveries = PostDeliveries()
    deliveries.follow([:], delivery([OutboxRelay(relay: Self.one, progress: .taken)]))
    #expect(deliveries.posts[Self.post.id]?.stage == .ended)
    let slow = [OutboxRelay(relay: Self.one, progress: .taken), OutboxRelay(relay: Self.two, attempts: 2)]
    deliveries.follow(item(slow), [:])
    #expect(deliveries.posts[Self.post.id]?.stage == .ended)
  }

  /// The row stays as high as it is while the ring counts, while the check stands and with a share that stays: a post
  /// being read below it would move.
  @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility3])
  func theRingIsNoHigherThanTheDots(size: DynamicTypeSize) async throws {
    let writer = await model().writer
    let post = try #require(HomePost(event: Self.post))
    func height() -> CGFloat {
      let row = HomePostRowContent(post: post).environment(\.accountWriter, writer).environment(\.dynamicTypeSize, size)
      return UIHostingController(rootView: row)
        .sizeThatFits(in: CGSize(width: 370, height: CGFloat.greatestFiniteMagnitude)).height
    }
    var stage: PostDelivery.Stage? { writer.deliveries.posts[Self.post.id]?.stage }
    let (first, second) = (OutboxRelay(relay: Self.one, progress: .taken), OutboxRelay(relay: Self.two))
    let dots = height()
    writer.follow(item([first, second], broadcast: true), [:])
    #expect(stage == .underWay && height() == dots)
    writer.follow([:], delivery([first, OutboxRelay(relay: Self.two, progress: .taken)]))
    #expect(stage == .arrived && height() == dots)
    writer.follow([:], delivery([first, OutboxRelay(relay: Self.two, progress: .refused, reason: "no")]))
    #expect(stage == .ended && height() == dots)
  }

  // MARK: The page

  @Test func thePageSaysHowThePostStandsOnEveryRelayAndPicksWhatLacksIt() async {
    let refused = OutboxRelay(relay: Self.two, progress: .refused, reason: "blocked: no")
    await sync.writes(to: [Self.one, Self.two, Self.three])
    let model = await model(known: delivery([OutboxRelay(relay: Self.one, progress: .taken), refused]))
    #expect(model.lines.map(\.relay).prefix(2) == [Self.one, Self.two])
    let standings = Dictionary(uniqueKeysWithValues: model.lines.map { ($0.relay, $0.standing) })
    #expect(standings[Self.one] == .has && standings[Self.two] == .refused && standings[Self.three] == .notAsked)
    #expect(model.lines.first { $0.relay == Self.two }?.reason == .said("blocked: no"))
    #expect(model.picked == [Self.three], "one that refused it waits for the user's word")

    await model.tryAgain()
    #expect(await sync.broadcasts == [[Self.two]])
    await model.broadcast()
    #expect(await sync.broadcasts.last == [Self.three])
  }

  /// What the app itself wrote down is a reason it has words for in every language, and nothing is said twice.
  @Test func theAppsOwnReasonsAreNoWordsOfARelay() async {
    let relays = [
      OutboxRelay(relay: Self.one, progress: .refused, reason: "auth-required: AUTH declined by the user"),
      OutboxRelay(relay: Self.two, progress: .givenUp, reason: "error: the relay did not answer"),
      OutboxRelay(relay: Self.three, attempts: 1, reason: "error: the relay could not be reached"),
    ]
    let model = await model(known: delivery(relays))
    let lines = Dictionary(uniqueKeysWithValues: model.lines.map { ($0.relay, $0) })
    #expect(lines[Self.one]?.standing == .refused && lines[Self.one]?.reason == .authNotAllowed)
    #expect(lines[Self.two]?.standing == .silent && lines[Self.two]?.reason == nil)
    #expect(lines[Self.three]?.standing == .triedAgain && lines[Self.three]?.reason == .notReached)
  }

  /// Every post that waits for such a relay stands so, also one it was not sent yet. The user's word does not send it
  /// sooner.
  @Test func aRelayThatTakesNoMoreForNowSaysSo() async {
    let relays = [
      OutboxRelay(relay: Self.one, progress: .taken),
      OutboxRelay(relay: Self.two, attempts: 1, reason: "rate-limited: slow down"),
      OutboxRelay(relay: Self.three, reason: "rate-limit: you note too much"),
    ]
    let model = await model()
    model.writer.follow(item(relays), [:])
    #expect(model.lines.map(\.standing).prefix(3) == [.has, .limited, .limited])
    #expect(model.lines.allSatisfy { $0.reason == nil } && model.missed.isEmpty)
  }

  /// Relays may keep what they have to themselves: an answer picks, and never sends anything by itself.
  @Test func askingTheRelaysSaysWhichLackIt() async {
    let more = RelayURL("wss://four.example.com")
    await sync.writes(to: [Self.one, Self.two, Self.three, more])
    await sync.answersChecks([Self.one: .has, Self.two: .lacks, Self.three: .silent])
    let model = await model()
    await model.check()
    let standings = Dictionary(uniqueKeysWithValues: model.lines.map { ($0.relay, $0.standing) })
    #expect(standings[Self.one] == .has && standings[Self.two] == .lacks && standings[Self.three] == .silent)
    #expect(standings[more] == .mayNotBeAsked)
    #expect(Set(model.picked) == [Self.two, more])
    #expect(model.asking.isEmpty)
    #expect(await sync.broadcasts.isEmpty)
  }

  /// One relay took the post once and the other sent it to this device, and both lost it. They get it again, and the page
  /// says how that goes, not what was known before.
  @Test func relaysThatLostThePostGetItAgain() async {
    let source = FixtureData.relays[0]
    await sync.writes(to: [])
    await sync.answersChecks([Self.one: .lacks, source: .lacks])
    let model = await model(known: delivery([OutboxRelay(relay: Self.one, progress: .taken, mayHold: true)]))
    func standings() -> [RelayURL: PostRelaysModel.Standing] {
      Dictionary(uniqueKeysWithValues: model.lines.map { ($0.relay, $0.standing) })
    }
    #expect(standings() == [Self.one: .has, source: .has])
    await model.check()
    #expect(standings() == [Self.one: .lacks, source: .lacks])
    await model.broadcast()
    #expect(await sync.broadcasts == [[Self.one, source]])
    model.writer.follow(
      item([OutboxRelay(relay: Self.one, mayHold: true), OutboxRelay(relay: source)], broadcast: true), [:])
    #expect(standings() == [Self.one: .waiting, source: .waiting])
    let refused = OutboxRelay(relay: source, progress: .refused, reason: "blocked: no")
    model.writer.follow([:], delivery([OutboxRelay(relay: Self.one, progress: .taken, mayHold: true), refused]))
    #expect(standings() == [Self.one: .has, source: .refused])
  }

  /// Its author took it back while the page was open: another try would not help.
  @Test func aPostThatWasDeletedMeanwhileSaysSo() async throws {
    await sync.writes(to: [Self.one])
    await sync.refusesBroadcasts(.deleted)
    let model = await model()
    await model.broadcast()
    #expect(try #require(model.problem).contains("deleted"))
  }

  @Test func aRelayIsAddedByItsAddressAndAPrivateKeyIsNeverRepeated() async throws {
    await sync.writes(to: [])
    let model = await model()
    model.typed = "four.example.com"
    model.add()
    #expect(model.picked == [RelayURL("wss://four.example.com")] && model.typed.isEmpty)
    let key = "nsec1" + String(repeating: "q", count: 58)
    model.typed = "wss://relay.example.com/" + key
    model.add()
    #expect(model.lines.count(where: { $0.relay.string.contains("nsec1") }) == 0)
    #expect(try #require(model.problem).contains("nsec1") == false)
  }

  /// Only its author may hand a protected post to a relay (NIP-70).
  @Test func aProtectedPostOfSomebodyElseIsNotSentOn() async {
    let protected = Self.author.sign(createdAt: 1_700_000_000, kind: 1, tags: [["-"]], content: "a protected post")
    let model = await model(protected)
    #expect(model.reach == .authorOnly && model.picked.isEmpty)
    await model.broadcast()
    #expect(await sync.broadcasts.isEmpty)
  }

  /// One's own goes to the write relays that lack it, and to none of the others it came from or was sent to.
  @Test func anOwnProtectedPostIsSentToTheOwnRelaysAlone() async {
    let post = Self.signer.sign(createdAt: 1_700_000_000, kind: 1, tags: [["-"]], content: "a protected post")
    await sync.writes(to: [Self.one, Self.two])
    await sync.answersChecks([Self.one: .lacks, Self.two: .lacks, Self.three: .lacks, FixtureData.relays[0]: .lacks])
    let refused = OutboxRelay(relay: Self.three, progress: .refused, reason: "blocked: no")
    let known = Delivery(id: post.id, relays: [OutboxRelay(relay: Self.one, progress: .taken), refused], endedAt: 1)
    let model = await model(post, known: [post.id: known])
    #expect(model.reach == .ownRelays && model.missed.isEmpty)
    await model.check()
    #expect(model.lines.count == 4 && model.picked == [Self.one, Self.two])
    #expect(model.lines.filter(model.canPick).map(\.relay) == [Self.one, Self.two])
    await model.broadcast()
    #expect(await sync.broadcasts == [[Self.one, Self.two]])
  }
}
