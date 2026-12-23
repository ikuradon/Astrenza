import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A query by tags alone whose caller picks the window from the coverage and asks for all of it (`QuerySpec.asksAgain`),
/// as Mentions does.
@Suite
struct AskingAgainTests {
  private typealias Fix = SyncFixtures
  private typealias Query = QueryFixtures
  private static let me = Fix.authors[0].publicKey
  private static let stranger = Fix.authors[1]

  private static func mention(_ second: Int64, _ number: Int = 0) -> Event {
    stranger.sign(createdAt: second, kind: 1, tags: [["p", me.hex]], content: "mention \(number) at \(second)")
  }

  private static func spec(_ window: ClosedRange<Int64>) -> QuerySpec {
    var spec = QuerySpec(
      authors: [], kinds: [1, 6, 7], tags: ["p": [me.hex]], until: window.upperBound, since: window.lowerBound, pages: 3
    )
    spec.relays = [Fix.relayA]
    spec.asksAgain = true
    return spec
  }

  /// Every question goes on where the one before was cut, so all of a long absence is read, and a second somebody filled
  /// is passed instead of hiding what is older.
  @Test func eachQuestionGoesOnWhereTheLastWasCut() throws {
    let flood = Fix.now - 5_000
    let spread = (0..<400).map { Self.mention(Fix.now - 10 - Int64($0) * 30) }.filter { $0.createdAt != flood }
    var driver = Query.driver(notes: 0)
    driver.relayEvents[Fix.relayA] = spread + (0..<120).map { Self.mention(flood, $0) }
    let window = (Fix.now - 20_000)...Fix.now
    var questions = 0
    var coverage = ShapeCoverage()
    while let hole = GapReport.subtract(
      coverage.covered(Self.spec(window).filter().shape, on: Fix.relayA), from: window
    )
    .last {
      questions += 1
      try #require(questions < 12, "it asks for \(hole) without end")
      Query.start(&driver, questions, Self.spec(hole))
      for interval in driver.recorded { coverage.record(interval) }
    }
    #expect(questions > 2)
    #expect(spread.allSatisfy { driver.stored.contains($0.id) })
  }

  /// An event that reached the relay after its time was asked for comes with the next question for that time.
  @Test func whatIsCoveredIsAskedForAgain() {
    let window = (Fix.now - 1_000)...Fix.now
    var driver = Query.driver(notes: 0)
    Query.start(&driver, 1, Self.spec(window))
    var coverage = ShapeCoverage()
    for interval in driver.recorded { coverage.record(interval) }
    #expect(coverage.covered(Self.spec(window).filter().shape, on: Fix.relayA) == [window])
    let late = Self.mention(Fix.now - 500)
    driver.relayEvents[Fix.relayA] = [late]
    Query.start(&driver, 2, Self.spec(window), coverage: coverage)
    #expect(driver.stored.contains(late.id))
  }
}
