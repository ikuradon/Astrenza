import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing
import UniformTypeIdentifiers

@testable import Astrenza
@testable import TimelineSources

/// What another app gets of a post that is dragged into it (docs/spec.md, "Long press").
@MainActor @Suite(.hangCap)
struct DraggedPostTests {
  private let writing = AccountWriterTests()

  private func text(_ provider: NSItemProvider) async -> String? {
    await withCheckedContinuation { done in
      _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) }
    }
  }

  private func link(_ provider: NSItemProvider) async -> URL? {
    await withCheckedContinuation { done in
      _ = provider.loadObject(ofClass: URL.self) { link, _ in done.resume(returning: link) }
    }
  }

  @Test func itIsTheTextWithTheAddressOrTheAddressAlone() async throws {
    let writer = try await writing.writer()
    let event = AccountWriterTests.post
    let post = try #require(HomePost(event: event))
    let address = await writer.address(of: post)
    let provider = DraggedPost.provider(of: post, by: writer)
    #expect(await text(provider) == "a post\n\n" + address)
    #expect(await link(provider)?.absoluteString == address)
    // Nobody saw yet what is behind a warning.
    let covered = TestSigner(label: "writer-author").sign(
      createdAt: 1_700_000_001, kind: 1, tags: [["content-warning", "spoiler"]], content: "the end of the film")
    writing.store.add([covered])
    let hidden = try #require(HomePost(event: covered))
    #expect(await text(DraggedPost.provider(of: hidden, by: writer)) == writer.address(of: hidden))
  }
}
