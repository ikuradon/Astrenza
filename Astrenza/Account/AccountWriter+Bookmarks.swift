import Compose
import HomeTimeline
import NostrKit

/// The account's bookmarks (docs/spec.md, "A post in a list"): the posts on its newest list of them, which any other app
/// may have written.
extension AccountWriter {
  /// Another app may have put in the one version of an article that it knew.
  func isBookmarked(_ post: HomePost) -> Bool {
    activity.bookmarks.contains(post.name) || activity.bookmarks.contains(.id(post.id))
  }

  /// Bookmarks the post, or no longer, on the newest list (`newest`), which takes a moment. What is tapped meanwhile goes
  /// with it, as one change: two made from the same list would take one of them back.
  func setBookmarked(_ post: HomePost, _ isSet: Bool) async {
    guard canWrite else { return tell(.readOnly) }
    bookmarkTaps.removeAll { $0.post.name == post.name }
    bookmarkTaps.append(BookmarkTap(post: post, isSet: isSet))
    activity.expectBookmark(post.name, isSet)
    if !isSet { activity.expectBookmark(.id(post.id), false) }
    guard !isBookmarking else { return }
    isBookmarking = true
    defer { isBookmarking = false }
    do {
      try await taps.carryOut { () async throws(WriteProblem) in
        while !bookmarkTaps.isEmpty { try await writeBookmarks() }
      }
    } catch {
      // What was tapped since goes with it: the menus say what the list holds, and one alert says why.
      let dropped = bookmarkTaps
      bookmarkTaps = []
      settle(dropped)
      tell(error)
    }
  }

  private func writeBookmarks() async throws(WriteProblem) {
    let list = try await newest(.bookmarks)
    if let list { activity.apply([list]) }
    let tapped = bookmarkTaps
    bookmarkTaps = []
    defer { settle(tapped) }
    var changes: [BookmarkChange] = []
    for tap in tapped {
      changes.append(
        BookmarkChange(
          post: tap.post.name, version: tap.post.id, isSet: tap.isSet,
          relay: tap.isSet ? await relayHint(for: tap.post.author) : nil))
    }
    try await publish { [changes] createdAt in .bookmarkList(list, changes, createdAt: createdAt) }
  }

  /// A later tap on the same post is still to be carried out.
  private func settle(_ done: [BookmarkTap]) {
    let waiting = Set(bookmarkTaps.map(\.post.name))
    activity.settleBookmarks(
      done.filter { !waiting.contains($0.post.name) }.flatMap { [$0.post.name, .id($0.post.id)] })
  }
}

/// A tap on "Bookmark" or "Remove bookmark" that is not carried out yet.
struct BookmarkTap {
  let post: HomePost
  let isSet: Bool
}
