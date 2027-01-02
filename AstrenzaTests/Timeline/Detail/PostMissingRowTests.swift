import AstrenzaDesign
import SwiftUI
import Testing
import TimelineSources

@testable import Astrenza

/// The place of a post that cannot be shown (docs/spec.md, "My relays only").
@MainActor
struct PostMissingRowTests {
  /// Somebody who reads their own relays only is told that no others were asked.
  @Test(arguments: [
    (false, "This post could not be found"),
    (true, "This post could not be found. Only your own relays were asked."),
  ])
  func aPostThatIsNotFoundSaysWhoWasAsked(_ ownRelaysOnly: Bool, _ words: String) throws {
    let display = ResolverDisplay.shared
    let saved = display.ownRelaysOnly
    defer { display.ownRelaysOnly = saved }
    display.ownRelaysOnly = ownRelaysOnly
    // As far from the left as in the row: a letter between two pixels is drawn otherwise than one on them.
    let line = HStack(spacing: 10) {
      Color.clear.frame(width: TimelineLayoutPolicy.avatarSize, height: TimelineLayoutPolicy.avatarSize)
      Text(verbatim: words)
    }
    .font(.subheadline)
    .foregroundStyle(.textSecondary)
    #expect(try MentionsLayoutTests.ends(PostMissingRow(missing: .notFound), with: line))
  }
}
