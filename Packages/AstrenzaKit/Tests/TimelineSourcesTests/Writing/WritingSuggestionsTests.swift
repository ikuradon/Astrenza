import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import TimelineSources

/// Whom and what the composer suggests (docs/spec.md, "The composer"), read from the store alone.
@MainActor @Suite(.hangCap)
struct WritingSuggestionsTests {
  nonisolated static let me = TestSigner(label: "writing-me")
  nonisolated static let alice = TestSigner(label: "writing-alice")
  nonisolated static let bob = TestSigner(label: "writing-bob")
  nonisolated static let hanako = TestSigner(label: "writing-hanako")

  static func suggestions() -> WritingSuggestions {
    let events = [
      alice.sign(createdAt: 1, kind: 0, content: #"{"name":"Alice"}"#),
      bob.sign(createdAt: 1, kind: 0, content: #"{"name":"not alice"}"#),
      hanako.sign(createdAt: 1, kind: 0, content: #"{"name":"ハナコ"}"#),
      me.sign(createdAt: 1, kind: 3, tags: [["p", bob.publicKey.hex]], content: ""),
      me.sign(createdAt: 10, kind: 1, tags: [["p", alice.publicKey.hex], ["t", "nostr"]], content: "#Nostr"),
      me.sign(
        createdAt: 20, kind: 1, tags: [["p", hanako.publicKey.hex], ["t", "写真"], ["t", "nostr"]],
        content: "#写真 #nostr"),
      me.sign(createdAt: 30, kind: 1, tags: [["t", "anostr"]], content: "#anostr"),
      alice.sign(createdAt: 40, kind: 1, tags: [["t", "others"]], content: "#others"),
    ]
    return WritingSuggestions(store: PostThreadSourceTests.SharedStore(events), account: me.publicKey)
  }

  @Test func peopleAreFoundOnTheDeviceTheFollowedFirst() async throws {
    let suggestions = Self.suggestions()
    func found(_ typed: String) async throws -> [PublicKey] { try await suggestions.people(typed).map(\.id) }
    #expect(try await found("ali") == [Self.bob.publicKey, Self.alice.publicKey])
    // Those written to last, before anything was typed.
    #expect(try await found("") == [Self.hanako.publicKey, Self.alice.publicKey])
    #expect(try await found("はな") == [Self.hanako.publicKey], "it is not converted yet")
    #expect(try await found("nobody").isEmpty)
    // By the name the user gave them, and what goes into the text is the public one.
    var petnames = Petnames()
    petnames.give("Uncle Bob", to: Self.bob.publicKey)
    let uncle = try await suggestions.people("uncle", petnames: petnames)
    #expect(uncle.map { $0.profile.name } == ["Uncle Bob"] && uncle.map { $0.profile.publicName } == ["not alice"])
  }

  /// The emoji picker wants people with a picture only: those without one do not push them out.
  @Test func whoIsNotWantedTakesNobodysPlace() async throws {
    let others = (0..<SearchFeed.peopleLimit).map {
      TestSigner(label: "writing-other-\($0)").sign(createdAt: 1, kind: 0, content: #"{"name":"Ali"}"#)
    }
    let store = PostThreadSourceTests.SharedStore(
      others + [Self.alice.sign(createdAt: 1, kind: 0, content: #"{"name":"Alice","picture":"https://a.example/1"}"#)])
    let suggestions = WritingSuggestions(store: store, account: Self.me.publicKey)
    #expect(try await suggestions.people("ali").count == WritingSuggestions.limit)
    #expect(try await suggestions.people("ali") { $0.profile.picture != nil }.map(\.id) == [Self.alice.publicKey])
  }

  /// Each letter ends the search for the one before, which reads many profiles: it goes on, and somebody is found before
  /// the typing stops.
  @Test func peopleAreFoundWhileSomebodyTypes() async throws {
    let others = (0..<SearchFeed.step * 2).map { Self.alice.sign(createdAt: Int64(1_000 + $0), kind: 0, content: "{}") }
    let store = TypingStore(others + [Self.hanako.sign(createdAt: 1, kind: 0, content: #"{"name":"Hanako"}"#)])
    let suggestions = WritingSuggestions(store: store, account: Self.me.publicKey)
    var found: [[PublicKey]?] = []
    for typed in ["h", "ha", "han"] {
      found.append(await Task { try? await suggestions.people(typed).map(\.id) }.value)
    }
    #expect(found == [nil, nil, [Self.hanako.publicKey]])
  }

  @Test func hashtagsAreTheAccountsOwnTheLastFirst() async throws {
    let suggestions = Self.suggestions()
    #expect(try await suggestions.hashtags("") == ["anostr", "写真", "nostr"])
    #expect(try await suggestions.hashtags("NOS") == ["nostr", "anostr"])
    #expect(try await suggestions.hashtags("Nostr") == ["anostr"], "it is written already")
    #expect(try await suggestions.hashtags("others").isEmpty)
  }
}

/// The next letter is typed while it reads profiles, which cancels whoever reads.
private struct TypingStore: EventStore {
  let events: [Event]

  init(_ events: [Event]) { self.events = events }

  func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }
  func events(matching filter: Filter) throws -> [Event] {
    if filter.kinds == [0] { withUnsafeCurrentTask { $0?.cancel() } }
    return events.filter(filter.matches)
  }
  func event(id: EventID) throws -> Event? { events.first { $0.id == id } }
  func relays(seen id: EventID) throws -> Set<RelayURL> { [] }
}
