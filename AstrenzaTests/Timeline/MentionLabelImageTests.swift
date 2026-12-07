import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The inline mention image is cached by what it draws. Synthetic authors of different seeds share ids
/// (0..<300) with different npubs and names; a cache keyed by id gave a mention the image of another
/// seed's author, so in a multi-seed launch the body text rewrapped when the mention resolved (seed 18,
/// row e01501: 230 -> 252 pt, measured outside any store batch).
@MainActor
struct MentionLabelImageTests {
  @Test func everyAuthorGetsItsOwnBoxWhateverWasRenderedBefore() {
    let earlier = SyntheticTimeline(seed: 17, count: 10).authors
    let later = SyntheticTimeline(seed: 18, count: 10).authors
    for (first, second) in zip(earlier, later) where first.shortNpub != second.shortNpub {
      for resolved in [false, true] {
        _ = MentionLabelImage.render(author: first, resolved: resolved, size: .large)
        let rendered = MentionLabelImage.render(author: second, resolved: resolved, size: .large)
        #expect(
          rendered.image.size == MentionLabelImage.boxSize(for: second, size: .large),
          "author \(second.id) resolved \(resolved)")
      }
    }
  }
}
