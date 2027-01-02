import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A hashtag's list and Mentions open at the newest and stay there while what they opened with comes; from then on the
/// post being read stays where it is (docs/spec.md, "Every other list").
@MainActor
@Suite(.serialized)
struct ListOpeningTests {
  typealias Fix = HomeFixtures

  enum Kind: CaseIterable {
    case hashtag, mentions
  }

  private static let me = Fix.key(0)

  /// Listed by both.
  private static func post(_ second: Int64) -> Event {
    Fix.event(Fix.key(1), second, tags: [["t", "walks"], ["p", me.hex]])
  }

  @Test(arguments: Kind.allCases, [false, true])
  func aListStaysAtTheNewestOnlyWhileItOpens(_ kind: Kind, opensLate: Bool) throws {
    let source =
      kind == .hashtag
      ? HomeTimelineSource(hashtag: "walks", account: Self.me, host: .display())
      : HomeTimelineSource(mentionsOf: Self.me, host: .display())
    source.opensAtNewest = true
    source.start((1...30).map { Self.post(Int64($0) * 100) }, cut: false)
    // On a tab that was not shown yet, the list takes only later what it opens with.
    if opensLate {
      source.receive([Self.post(3_100)])
      source.opened()
    }
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.beginSetup("opening")
    sim.idle(3)
    func isOnTop(_ second: Int64) throws -> Bool {
      let offset = try #require(sim.offset(of: HomeTimelineSource.rowID(Self.post(second).id)))
      return abs(offset) <= ContainerSimulation.threshold
    }
    if !opensLate {
      source.receive([Self.post(3_100)])
      source.opened()
      sim.idle(3)
    }
    #expect(try isOnTop(3_100))

    source.receive([Self.post(3_200)])
    sim.idle(3)
    #expect(source.rowIDs.first == HomeTimelineSource.rowID(Self.post(3_200).id))
    #expect(try isOnTop(3_100), "the list moved to a post that came later")
  }

  /// The tab that made room for the button for a new post is closed and opened again from a menu (docs/spec.md, "The
  /// compose button"), and another bar makes the lists of all tabs anew: the rows are the same, and so is the place.
  @Test(arguments: Kind.allCases)
  func aListMadeAnewBeginsWhereTheLastOneStood(_ kind: Kind) throws {
    let source =
      kind == .hashtag
      ? HomeTimelineSource(hashtag: "walks", account: Self.me, host: .display())
      : HomeTimelineSource(mentionsOf: Self.me, host: .display())
    source.opensAtNewest = true
    source.start((1...30).map { Self.post(Int64($0) * 100) }, cut: false)
    source.opened()
    let first = ContainerSimulation(home: source)
    first.beginSetup("first")
    first.idle(3)
    first.momentum.isTracking = true
    for _ in 0..<10 { first.step(scroll: 70) }
    first.momentum.isTracking = false
    first.idle(3)
    let place = try #require(source.readingAnchor)
    #expect(place.rowID != source.rowIDs.first)
    first.tearDown()

    let next = ContainerSimulation(home: source)
    defer { next.tearDown() }
    next.beginSetup("next")
    next.idle(3)
    #expect(source.readingAnchor == place)
    #expect(abs(try #require(next.offset(of: place.rowID)) - place.offset) <= ContainerSimulation.threshold)
  }
}
