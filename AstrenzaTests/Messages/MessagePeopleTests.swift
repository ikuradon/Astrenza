import Compose
import NostrKit
import NostrTestSupport
import Testing

@testable import Astrenza

/// What a conversation is called (docs/spec.md, "Direct messages").
@MainActor @Suite(.hangCap)
struct MessagePeopleTests {
  /// Anybody in a group can name it. A name cannot turn the text around, and one nobody can see is none.
  @Test func aGroupsNameCannotTurnTheTextOrBeInvisible() throws {
    let world = try MessagesHarness()
    let people = world.model.people
    let group = Conversation([world.alice.publicKey, world.bob.publicKey], without: world.me.publicKey)
    let names = people.title(of: group, named: nil)
    #expect(people.title(of: group, named: "Lunch \u{1F469}\u{200D}\u{1F373}") == "Lunch \u{1F469}\u{200D}\u{1F373}")
    #expect(people.title(of: group, named: "Lunch \u{202E}yadot") == "Lunch \u{FFFD}yadot")
    for name in ["\u{200B}", "\u{2060} \u{3164}", "\u{202E}"] { #expect(people.title(of: group, named: name) == names) }
  }
}
