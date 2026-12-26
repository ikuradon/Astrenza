import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The rows of Mentions while they show.
extension MentionedRowsTests {
  /// A row on the screen says at once who joined it or went, in the lines it has: a line more or less would move the card
  /// below it. It gets the other form at a pull, also one while the list still moves, or once it is off the screen.
  @Test func aRowOnTheScreenKeepsItsLines() async throws {
    let (first, second) = (like(100, 1), like(200, 2))
    let (list, feed) = try await list([first, reply(50)])
    let row = row(first)
    var declared: [Bool] = []
    list.addApplyObserver { declared.append($0.heightChanges[row] != nil) }
    hold.onScreen = true
    try await receive([second], list, feed, at: 2)
    #expect(drawn(row, list) == [2, 1])
    #expect(!isSeveral(row, list))
    // What a look at the relays brought goes in; nobody pulled for it.
    list.showWaitingRows()
    list.tick(now: 2.5)
    #expect(!isSeveral(row, list))
    #expect(!declared.contains(true))

    hold.decelerating = true
    list.tick(now: 3)
    list.refresh()
    list.tick(now: 4)
    #expect(!isSeveral(row, list))
    hold.decelerating = false
    list.tick(now: 5)
    #expect(isSeveral(row, list))
    #expect(declared.last == true)

    declared = []
    let deletion = Self.people[2].sign(createdAt: 300, kind: 5, tags: [["e", second.id.hex]], content: "")
    try await receive([deletion], list, feed, at: 6)
    #expect(drawn(row, list) == [1])
    #expect(isSeveral(row, list))
    #expect(!declared.contains(true))
    hold.onScreen = false
    list.tick(now: 7)
    #expect(!isSeveral(row, list))
    #expect(declared.last == true)
  }
}
