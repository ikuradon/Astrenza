import Foundation
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI

/// Two made-up posts, drawn like any other: one with a link and a picture, which shows as its blurhash since there is
/// none to load, and one of text alone. The picture is a wide one, so the second post, and with it the room between
/// the two, shows at the largest pictures too. Nothing in them takes a tap.
struct SamplePosts: View {
  let look: RowLook
  /// Nil: the size of everything around it.
  let size: DynamicTypeSize?
  @State private var posts = SamplePosts.make(now: Int64(Date.now.timeIntervalSince1970))
  @Environment(\.dynamicTypeSize) private var current

  var body: some View {
    VStack(spacing: 0) {
      ForEach(posts) { post in
        HomePostRowContent(post: shown(post)).listedPostPadding(of: post, look)
        Divider()
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .environment(\.rowLook, look)
    .dynamicTypeSize(size ?? current)
    // Half of the page at most stays for them, whatever the size of the text.
    .containerRelativeFrame(.vertical, alignment: .top) { height, _ in min(height * 0.42, 340) }
    .background(Color(uiColor: .systemBackground))
    .clipped()
    .overlay(alignment: .bottom) { Divider() }
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Two posts as an example of how posts look")
    .accessibilityIdentifier("display.sample")
  }

  /// Their writers are masked like everybody.
  private func shown(_ post: HomePost) -> HomePost {
    var names = Petnames.none
    names.mask = AppPreferences.shared.masksPeople ? PeopleMask() : nil
    var post = post
    post.profile = names.profile(post.profile, of: post.author)
    return post
  }

  static func make(now: Int64) -> [HomePost] {
    [
      post(
        1, by: String(localized: "Vega"),
        String(localized: "Clear skies tonight. Where to look: https://example.com/sky"),
        at: now - 5 * 60,
        body: .media([
          HomeMedia(
            // No address, or the row would wait for it.
            url: "sky", isVideo: false, width: 1_600, height: 600,
            blurhash: Blurhash("LEHV6nWB2yk8pyo0adR*.7kCMdnj"))
        ])),
      post(
        2, by: String(localized: "Altair"), String(localized: "Good night, everybody."), at: now - 26 * 60 * 60,
        body: .text),
    ].compactMap(\.self)
  }

  private static func post(
    _ number: UInt8, by name: String, _ text: String, at time: Int64, body: HomePost.Body
  ) -> HomePost? {
    let bytes = [UInt8](repeating: number, count: 32)
    guard let id = EventID(bytes: bytes), let author = PublicKey(bytes: bytes) else { return nil }
    return HomePost(
      id: id, author: author, createdAt: time, text: text, body: body, profile: HomeProfile(name: name, picture: nil))
  }
}
