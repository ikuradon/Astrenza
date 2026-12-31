import Foundation
import NostrKit
import NostrTestSupport
import Testing

@testable import AlertCore

private let me = TestSigner(label: "alerts-me")
private let alice = TestSigner(label: "alerts-alice")

/// What an account keeps of its notifications.
struct AlertBookTests {
  private static let day: Int64 = 86_400
  private static let now: Int64 = 1_000_000_000

  private func alert(_ number: Int, at time: Int64) -> Alert {
    let event = alice.sign(createdAt: time, kind: 1, content: "\(number)")
    return Alert(
      account: me.publicKey, kind: .reply, event: event.id, person: alice.publicKey, name: "Alice", post: event.id,
      text: nil, at: time)
  }

  private func stored(_ book: AlertBook) throws -> AlertBook {
    try JSONDecoder().decode(AlertBook.self, from: JSONEncoder().encode(book))
  }

  /// Nothing that is forgotten may ring again.
  @Test func whatWasToldStaysToldWhenItsIdIsForgotten() throws {
    var book = AlertBook()
    book.choose(AlertChoices(), at: Self.now)
    let many = (1...AlertBook.announcedLimit + 20).map { alert($0, at: Self.now + Int64($0)) }
    book.announce(many, at: Self.now + 1_000)
    let kept = try stored(book)
    #expect(kept == book)
    #expect(kept.isAnnounced(many[520 - 1].event) && !kept.isAnnounced(many[0].event))
    let unknown = many.filter { !kept.isAnnounced($0.event) }
    #expect(unknown.allSatisfy { $0.at <= kept.newsBegins(at: Self.now + 1_000) })

    let later = Self.now + 15 * Self.day
    book.announce([alert(0, at: later - 1)], at: later)
    #expect(many.allSatisfy { !book.isAnnounced($0.event) && $0.at <= book.newsBegins(at: later) })
  }

  /// What came until then is in the tab, before the eyes of whoever chooses.
  @Test func aChoiceAnnouncesNothingOld() throws {
    var book = AlertBook()
    var choices = book.choices
    #expect(choices.isOn && choices.from == .everyone && choices.kinds == [.reply, .mention, .quote, .zap])
    choices.kinds.insert(.reaction)
    choices.people = [alice.publicKey]
    book.choose(choices, at: Self.now)
    #expect(book.newsBegins(at: Self.now + 60) == Self.now)
    #expect(try stored(book).choices == choices)
  }

  /// Its first two relays each time, one of the next six in turn, none beyond.
  @Test func aLookAsksThreeOfTheFirstEightRelays() {
    var book = AlertBook()
    #expect(book.relays(of: ["a", "b"]) == ["a", "b"])
    #expect(book.relays(of: ["a", "b", "c"]) == ["a", "b", "c"])
    let own = "abcdefghij".map(String.init)
    let thirds = (1...7).map { round in
      let asked = book.relays(of: own)
      #expect(asked.count == 3 && asked.prefix(2) == ["a", "b"])
      book.asked(at: Int64(round))
      return asked[2]
    }
    #expect(thirds == ["c", "d", "e", "f", "g", "h", "c"])
    #expect(book.askedAt == 7)
  }

  @Test func whatALaterVersionWroteIsNoChoice() throws {
    let json = #"{"choices":{"isOn":true,"kinds":["reply","wave"],"from":"nobody","people":["not a key"]},"since":5}"#
    let book = try JSONDecoder().decode(AlertBook.self, from: Data(json.utf8))
    #expect(book.choices.kinds == [.reply] && book.choices.from == .everyone && book.choices.people.isEmpty)
    #expect(book.since == 5 && book.askedAt == nil)
  }
}
