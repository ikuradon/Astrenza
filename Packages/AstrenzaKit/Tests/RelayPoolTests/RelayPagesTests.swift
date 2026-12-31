import AstrenzaCore
import Foundation
import HTTPFetch
import NostrKit
import RelayCore
import RelayPoolTestSupport
import Synchronization
import Testing

@testable import RelayPool

/// A relay's page about itself is asked for once a day, whoever asks, over launches (decision 0002, "NIP-11
/// documents").
@Suite(.serialized, .hangCap)
struct RelayPagesTests {
  let relay = RelayURL("wss://page.example.com")
  let clock = ManualWallClock(following: ManualMonotonicClock())

  /// Answers every question alike, and counts them.
  final class Relay: RelayInformationFetcher {
    let answer: Mutex<Result<RelayInformationDocument, any Error>>
    let asked = Mutex(0)

    init(_ answer: Result<RelayInformationDocument, any Error>) {
      self.answer = Mutex(answer)
    }

    var count: Int { asked.withLock { $0 } }

    func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument {
      asked.withLock { $0 += 1 }
      await Task.yield()
      return try answer.withLock { $0 }.get()
    }
  }

  @Test func aPageIsAskedForOnceADayOverLaunches() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "Relays/Pages.json")
    let said = RelayInformationDocument(
      maxSubscriptions: 3, maxLimit: .max, authRequired: true, supportedNIPs: [1, 50])
    let network = Relay(.success(said))
    let pages = RelayPages(network, file: file, clock: clock)
    // Two accounts that start together, and one later.
    async let one = pages.fetch(relay)
    async let other = pages.fetch(relay)
    #expect(try await [one, other] == [said, said])
    #expect(try await pages.fetch(relay) == said)
    #expect(network.count == 1)

    clock.jump(by: .minutes(23 * 60))
    let relaunched = RelayPages(network, file: file, clock: clock)
    #expect(try await relaunched.fetch(relay) == said)
    #expect(network.count == 1)
    clock.jump(by: .minutes(60))
    _ = try await relaunched.fetch(relay)
    #expect(network.count == 2)
  }

  /// What a pool does with a page that is not there: it asks at the session and at every return to the front.
  @Test(arguments: [
    (HTTPSLoadError.status(404), 1), (.redirectRefused, 1),
    // Perhaps nobody was reached: no network, one that carries nothing, or a Wi-Fi's sign-in page answers for every name.
    (.network, 5), (.timedOut, 5), (.notAPublicHost, 5),
  ])
  func aPageThatCannotBeReadWaitsADayToo(error: HTTPSLoadError, asked: Int) async {
    let network = Relay(.failure(error))
    let bed = PoolTestBed(informationFetcher: RelayPages(network, file: nil, clock: clock))
    _ = await bed.open(relay)
    for _ in 0..<4 {
      await bed.pool.setForeground(false)
      await bed.pool.setForeground(true)
      await bed.pool.drain()
    }
    #expect(network.count == asked)
    #expect(await bed.events.contains(.information(relay, nil)))
  }

  /// A page a day old runs out of time on a network that is there and carries nothing. The relay searches again as soon
  /// as something passes, also after a relaunch, and not a day later.
  @Test func aTunnelDoesNotCostARelaysPageForADay() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "Pages.json")
    let said = RelayInformationDocument(supportedNIPs: [50])
    let network = Relay(.success(said))
    let pages = RelayPages(network, file: file, clock: clock)
    #expect(try await pages.fetch(relay) == said)
    clock.jump(by: .minutes(24 * 60))
    network.answer.withLock { $0 = .failure(HTTPSLoadError.timedOut) }
    await #expect(throws: HTTPSLoadError.timedOut) { _ = try await pages.fetch(relay) }
    network.answer.withLock { $0 = .success(said) }
    clock.jump(by: .minutes(1))
    #expect(try await RelayPages(network, file: file, clock: clock).fetch(relay) == said)
    #expect(try await pages.fetch(relay) == said)
  }

  /// A relay that wants fewer connections is not asked for its page either, and what is known of it still counts.
  @Test func aRelayThatIsLeftAloneIsNotAskedForItsPage() async throws {
    let time = ManualMonotonicClock()
    let ledger = SharedConnectionLedger(clock: time)
    let said = RelayInformationDocument(maxLimit: 100)
    let network = Relay(.success(said))
    let pages = RelayPages(network, file: nil, ledger: ledger, clock: clock)
    let known = RelayURL("wss://known.example.com")
    _ = try await pages.fetch(known)
    for relay in [relay, known] { _ = ledger.refused(relay, retryAfter: .minutes(5), now: time.now) }
    await #expect(throws: RelayPages.Unreadable.self) { _ = try await pages.fetch(relay) }
    #expect(try await pages.fetch(known) == said)
    #expect(network.count == 1)
    time.move(to: time.now + .minutes(5))
    #expect(try await pages.fetch(relay) == said)
  }

  /// A page with a hundred thousand numbers is not kept whole.
  @Test func aStrangersListIsKeptShort() async throws {
    let network = Relay(.success(RelayInformationDocument(supportedNIPs: [-5, 50, 50] + Array(100...100_000))))
    let page = try await RelayPages(network, file: nil, clock: clock).fetch(relay)
    #expect(page.supportedNIPs.count == RelayPages.keptNIPs && page.supportedNIPs.first == 50)
  }
}
