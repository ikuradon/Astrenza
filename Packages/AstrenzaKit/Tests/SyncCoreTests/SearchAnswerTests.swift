import NostrKit
import RelayCore
import Testing

@testable import SyncCore

/// What a relay's answer to a search says of its order (decision 0005, section 4).
struct SearchAnswerTests {
  @Test(
    arguments: [
      ([], true), ([5], true), ([9, 7, 7, 3], true), ([5, 5, 5], true),
      // One post out of place, wherever it stands.
      ([1, 9, 8, 7], true), ([9, 8, 10, 7], true), ([9, 3, 8, 7], true), ([9, 8, 7, 12], true), ([3, 9], true),
      // Sorted by something else.
      ([1, 2, 3], false), ([9, 3, 8, 2, 7], false), ([5, 9, 1, 8], false), ([4, 5, 4, 5, 4], false),
    ] as [([Int64], Bool)])
  func anAnswerIsNewestFirstButForOnePost(times: [Int64], isNewestFirst: Bool) {
    #expect(SyncMachine.isNewestFirst(times) == isNewestFirst)
  }
}
