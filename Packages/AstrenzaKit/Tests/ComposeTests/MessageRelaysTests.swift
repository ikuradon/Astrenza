import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import Compose

/// The list of relays for messages as the user edits it (docs/spec.md, "Direct messages").
struct MessageRelaysTests {
  private let account = TestSigner(label: "message-relays")

  private func entries(_ names: String...) -> [RelayListEntry] {
    names.map { RelayListEntry(url: "wss://\($0).example.com", read: true, write: true) }
  }

  /// Three of the read relays, and none that only takes posts.
  @Test func aFirstListBeginsWithTheReadRelays() throws {
    let list = account.sign(
      createdAt: 1, kind: 10_002,
      tags: [
        ["r", "wss://a.example.com"], ["r", "wss://b.example.com", "write"], ["r", "wss://c.example.com", "read"],
        ["r", "wss://d.example.com"], ["r", "wss://e.example.com"],
      ], content: "")
    #expect(MessageRelays.suggested(from: list) == entries("a", "c", "d"))
    let draft = try #require(try EventDraft.messageRelayList(nil, edited: entries("a", "c"), from: [], createdAt: 5))
    #expect(
      draft.kind == 10_050 && draft.tags == [["relay", "wss://a.example.com"], ["relay", "wss://c.example.com"]])
  }

  /// Another app added a relay after the editor opened, and keeps a tag of its own.
  @Test func whatAnotherAppWroteStays() throws {
    let newest = account.sign(
      createdAt: 9, kind: 10_050,
      tags: [
        ["relay", "wss://a.example.com"], ["other", "1"], ["relay", "wss://b.example.com"],
        ["relay", "wss://theirs.example.com"],
      ], content: "")
    let draft = try #require(
      try EventDraft.messageRelayList(newest, edited: entries("b", "new"), from: entries("a", "b"), createdAt: 5))
    #expect(
      draft.tags == [
        ["other", "1"], ["relay", "wss://b.example.com"], ["relay", "wss://theirs.example.com"],
        ["relay", "wss://new.example.com"],
      ])
    #expect(draft.createdAt == 10)
    #expect(
      try EventDraft.messageRelayList(newest, edited: entries("a", "b"), from: entries("a", "b"), createdAt: 5) == nil)
  }

  @Test func aListNobodyCouldWriteToIsRefused() {
    let newest = account.sign(createdAt: 9, kind: 10_050, tags: [["relay", "wss://a.example.com"]], content: "")
    #expect(throws: ComposeRefusal.noMessageRelay) {
      try EventDraft.messageRelayList(newest, edited: [], from: entries("a"), createdAt: 5)
    }
  }
}
