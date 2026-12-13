import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Live coverage across interruptions, AUTH, a new filter, a slot yield and a replaced session, and what Home shows
/// after an hour of live reading (decision 0002, "Live coverage").
struct SyncMachineLivePieceTests {
  typealias Fix = SyncFixtures
  typealias Live = SyncMachineLiveCoverageTests

  // MARK: - Interruptions

  /// One chunk is closed (rate limited) and served again a minute later: the stretch before the interruption is
  /// recorded, nothing after it, since no page covered the stretch the chunk was away. The next resume pages from the
  /// first piece's end.
  @Test func anInterruptionStopsRecordingUntilTheNextResume() throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    var mark = driver.commands.count
    driver.send(.streamInterrupted(Fix.relayA, live, RelayReason("rate-limited: slow down")))
    let first = Live.interval(Live.start...(Live.start + 300 - Live.overlap))
    #expect(Live.recorded(driver, after: mark) == [first])
    Live.posted(&driver, [Live.start + 330])
    driver.unix = Live.start + 360
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 900
    Live.deliver(&driver, live, [Live.start + 900])
    mark = driver.commands.count
    driver.send(.background)
    #expect(Live.recorded(driver, after: mark).isEmpty)
    #expect(Live.unsound([first], driver).isEmpty)
    let across = Live.interval(Live.start...(Live.start + 900 - Live.overlap))
    #expect(!Live.unsound([across], driver).isEmpty, "a span recorded across an interruption")
    #expect(Live.resumeStart(&driver) == first.until + 1)
  }

  /// The relay closes a chunk as auth-required, an AUTH question opens, or the relay cannot serve the account: the
  /// piece is dropped unrecorded.
  @Test(arguments: ["closed", "question", "cannotServe"])
  func authVoidsThePiece(_ how: String) throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    driver.unix = Live.start + 400
    let mark = driver.commands.count
    switch how {
    case "closed": driver.send(.streamInterrupted(Fix.relayA, live, RelayReason("auth-required: members only")))
    case "question": driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    default: driver.send(.routeCannotServe(Fix.relayA, reason: "AUTH required without a signer"))
    }
    driver.unix = Live.start + 500
    driver.send(.background)
    #expect(Live.recorded(driver, after: mark).isEmpty)
  }

  /// The relay ends a chunk's backlog with a NIP-67 `auth` hint and no CLOSED: it may have sent an unauthenticated
  /// reader less, so nothing of the stream is recorded, as for a page with that hint; also not once it is served again
  /// without the hint after an interruption.
  @Test func anAuthHintOnTheStreamsEOSERecordsNothing() throws {
    var (driver, live) = try Live.started()
    let mark = driver.commands.count
    driver.send(.streamServed(Fix.relayA, live, [.auth]))
    #expect(driver.machine.relays[Fix.relayA]?.pieceStart == nil)
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    driver.send(.streamInterrupted(Fix.relayA, live, RelayReason("rate-limited: slow down")))
    driver.unix = Live.start + 360
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 900
    Live.deliver(&driver, live, [Live.start + 900])
    driver.send(.background)
    #expect(Live.recorded(driver, after: mark).isEmpty)
  }

  /// A replan gives relay A a second author: the old stream's piece is recorded under its own shape, the new stream's
  /// under the new one.
  @Test func aNewFilterRecordsEachPieceUnderItsOwnShape() throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    driver.unix = Live.start + 400
    var mark = driver.commands.count
    let table = [0: [Fix.relayA], 1: [Fix.relayA]]
    driver.send(
      .routesChanged(
        SyncRoutes(
          follows: [Fix.authors[0].publicKey, Fix.authors[1].publicKey], routes: Fix.routes(table), ownReadRelays: [],
          coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    #expect(Live.recorded(driver, after: mark).first == Live.interval(Live.start...(Live.start + 300 - Live.overlap)))
    let next = try #require(driver.machine.relays[Fix.relayA]?.live)
    #expect(next != live)
    driver.send(.streamServed(Fix.relayA, next))
    driver.unix = Live.start + 1000
    Live.deliver(&driver, next, [Live.start + 990], author: 1)
    mark = driver.commands.count
    driver.send(.background)
    let both = Filter(authors: [Fix.authors[0].publicKey, Fix.authors[1].publicKey], kinds: SyncConfig().kinds).shape
    #expect(Live.recorded(driver, after: mark) == [Live.interval((Live.start + 400)...(Live.start + 940), shape: both)])
  }

  /// A one-slot relay: the stream yields its slot to a discovery fetch, which ends its piece; the next send starts a
  /// piece of its own when it is served.
  @Test func aSlotYieldEndsThePieceAndTheNextSendStartsItsOwn() throws {
    var (driver, live) = try Live.started(information: RelayInformation(maxSubscriptions: 1))
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    driver.unix = Live.start + 400
    var mark = driver.commands.count
    driver.send(.slotWanted(Fix.relayA, true))
    #expect(driver.machine.relays[Fix.relayA]?.live == nil)
    #expect(Live.recorded(driver, after: mark) == [Live.interval(Live.start...(Live.start + 240))])
    driver.unix = Live.start + 500
    driver.send(.slotWanted(Fix.relayA, false))
    let next = try #require(driver.machine.relays[Fix.relayA]?.live)
    driver.send(.streamServed(Fix.relayA, next))
    driver.unix = Live.start + 800
    Live.deliver(&driver, next, [Live.start + 800])
    mark = driver.commands.count
    driver.send(.background)
    #expect(Live.recorded(driver, after: mark) == [Live.interval((Live.start + 500)...(Live.start + 740))])
  }

  /// The shell replaced the relay's session (a re-role): the piece ends at the last message heard on the old socket,
  /// and the new socket starts with nothing heard.
  @Test func aReplacedSessionEndsThePieceAtTheLastMessageOnTheOldSocket() throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    driver.unix = Live.start + 400
    // The pages up to the new stream stay unanswered: their answers would be heard on the new socket.
    driver.autoAnswer = false
    let mark = driver.commands.count
    driver.send(.sessionReplaced(Fix.relayA))
    #expect(Live.recorded(driver, after: mark) == [Live.interval(Live.start...(Live.start + 240))])
    #expect(driver.machine.heard[Fix.relayA] == nil)
    driver.unix = Live.start + 500
    driver.send(.background)
    #expect(Live.recorded(driver, after: mark).count == 1, "the new stream was never served")
  }

  // MARK: - Home after live reading

  /// An hour of live reading (thirty notes, more than the resume's two pages), three hours in the background with sixty
  /// more notes, then the foreground: the gap row starts where the stream ended, above every note already read.
  @Test func theGapAfterABackgroundStartsWhereTheStreamEnded() throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    for minute in 1...30 {
      driver.unix = Live.start + Int64(minute) * 100
      Live.deliver(&driver, live, [driver.unix])
    }
    driver.unix = Live.start + 3600
    driver.send(.heard(Fix.relayA))
    driver.unix += 30
    driver.send(.background)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.background)))
    let away = driver.unix
    Live.posted(&driver, (1...60).map { away + Int64($0) * 180 })
    driver.unix = away + 3 * 3600 + 60
    driver.send(.foreground)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let rows = driver.machine.homeGaps(unixNow: driver.unix).rows
    #expect(!rows.isEmpty, "the absence holds more than the resume's pages")
    #expect(rows.allSatisfy { $0.lowerBound == Live.start + 3600 - Live.overlap + 1 }, "\(rows)")
  }

  /// An hour of live reading, then a pull: the resume pages only from where the stream ended, so no gap row lands over
  /// the posts the stream brought.
  @Test func aPullAfterAnHourOfLiveReadingLeavesNoGapOverStoredPosts() throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    for minute in 1...30 {
      driver.unix = Live.start + Int64(minute) * 100
      Live.deliver(&driver, live, [driver.unix])
    }
    driver.unix = Live.start + 3600
    driver.send(.heard(Fix.relayA))
    driver.unix += 100
    driver.autoAnswer = false
    let mark = driver.commands.count
    driver.send(.resume)
    // The piece is recorded in the same step and not confirmed yet: the resume and the new stream start above it.
    let piece = Live.interval(Live.start...(Live.start + 3600 - Live.overlap))
    #expect(Live.recorded(driver, after: mark) == [piece])
    #expect(driver.machine.ranges.values.map(\.since) == [piece.until + 1])
    #expect(driver.machine.relays[Fix.relayA]?.liveSince == piece.until - Live.overlap)
    driver.autoAnswer = true
    for id in driver.pending.keys.sorted(by: { $0.description < $1.description }) { driver.answer(id) }
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.homeGaps(unixNow: driver.unix).rows.isEmpty)
  }

  /// Retention ran while the stream was served: it may have evicted events of the running piece, so the piece is
  /// dropped, as coverage is never recorded over evicted events.
  @Test func retentionDropsTheRunningPiece() throws {
    var (driver, live) = try Live.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Live.start + 300
    Live.deliver(&driver, live, [Live.start + 300])
    driver.send(.requestRetention)
    #expect(driver.commands.contains(.runRetention))
    driver.send(.retentionFinished(undecodableShapes: [], coverage: CoverageSnapshot(kinds: SyncConfig().kinds)))
    #expect(driver.machine.relays[Fix.relayA]?.pieceStart == nil)
    driver.unix = Live.start + 900
    Live.deliver(&driver, live, [Live.start + 900])
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Live.recorded(driver, after: mark).isEmpty)
  }
}
