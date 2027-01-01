import Compose
import HomeTimeline
import NostrKit
import NostrTestSupport
import Sync
import Testing
import TimelineSources

@testable import Astrenza

/// What a tap on "Bookmark" does to the account's list (docs/spec.md, "A post in a list"): it never loses what another
/// app or another device put into it.
@MainActor
struct AccountBookmarkTests {
  private let base = AccountWriterTests()
  private let author = TestSigner(label: "bookmark-author")
  private var sync: FakeSync { base.sync }

  private func post(_ number: Int64) throws -> HomePost {
    try #require(HomePost(event: author.sign(createdAt: number, kind: 1, content: "post \(number)")))
  }

  private func list(_ tags: [NostrKit.Tag], at time: Int64 = 1_700_000_050) -> Event {
    AccountWriterTests.signer.sign(createdAt: time, kind: 10_003, tags: tags, content: "sealed by another app")
  }

  /// Not read yet, and the relays are silent: nothing is written, though this device has an older list, and the menu says
  /// again what that one holds.
  @Test func withoutTheRelaysWordNothingIsWritten() async throws {
    let writer = try await base.writer()
    let (old, new) = (try post(1), try post(2))
    let known = list([["e", old.id.hex]])
    base.store.add([known])
    base.activity.apply([known])
    await writer.setBookmarked(new, true)
    #expect(writer.problem == .newestUnknown(.bookmarks, silent: []))
    #expect(await sync.published.isEmpty)
    #expect(!writer.isBookmarked(new) && writer.isBookmarked(old))
    #expect(writer.problem?.message.contains("bookmarks") == true)
  }

  /// Another device wrote a newer list meanwhile, with what this app does not know and a private part: all of it stays.
  @Test func theNewestListOfAnotherDeviceIsAddedTo() async throws {
    let writer = try await base.writer()
    let (old, theirs, new) = (try post(1), try post(2), try post(3))
    base.activity.apply([list([["e", old.id.hex]])])
    let newest = list(
      [["t", "tulips"], ["e", theirs.id.hex, "wss://relay.example.com"], ["x", "?"]], at: 1_700_000_090)
    await sync.setNewest(.bookmarks, .newest(newest))
    await writer.setBookmarked(new, true)
    let written = try #require(await sync.published.last)
    #expect(written.content == newest.content && written.tags == newest.tags + [["e", new.id.hex]])
    #expect(writer.isBookmarked(theirs) && writer.isBookmarked(new) && !writer.isBookmarked(old))

    await sync.setNewest(.bookmarks, .newest(written))
    await writer.setBookmarked(theirs, false)
    #expect(await sync.published.last?.tags == [["t", "tulips"], ["x", "?"], ["e", new.id.hex]])
  }

  /// Posts are bookmarked one after the other, quicker than the relays answer: every one of them is in the list, and the
  /// last tap on one counts.
  @Test func quickTapsAreAllCarriedOut() async throws {
    let writer = try await base.writer()
    let posts = try (1...4).map { try post($0) }
    await sync.setNewest(.bookmarks, .newest(list([["e", posts[0].id.hex]])))
    let taps = [(posts[1], true), (posts[2], true), (posts[0], false), (posts[3], true), (posts[2], false)].map { tap in
      Task { await writer.setBookmarked(tap.0, tap.1) }
    }
    for tap in taps { await tap.value }
    #expect(writer.problem == nil)
    #expect(await sync.published.last?.tags == [["e", posts[1].id.hex], ["e", posts[3].id.hex]])
    #expect(posts.map(writer.isBookmarked) == [false, true, false, true])
  }
}
