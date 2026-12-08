import TimelineSpikeKit

/// The pill's avatars: authors of the new posts shown above the reading position since the user last acknowledged
/// them.
extension TimelineStore {
  /// Authors of posts just inserted above all others, newest first: they go before the ones noted earlier; each
  /// author once, at most `TimelinePendingPill.maximumAvatars`.
  func noteNewPostAuthors(_ authors: [Int]) {
    var seen = Set<Int>()
    let merged = (authors + newPostAuthors).filter { seen.insert($0).inserted }
    newPostAuthors = Array(merged.prefix(TimelinePendingPill.maximumAvatars))
  }
}

/// Lookups and conveniences over the store's own state.
extension TimelineStore {
  /// The row's post grows when expanded: long text or a content warning.
  func isExpandable(_ id: TimelineRowID) -> Bool {
    event(id).map { $0.body.isLong || $0.contentWarning != nil } ?? false
  }

  var gapID: TimelineRowID? {
    rows.first { event($0.id)?.kind == .gap }?.id
  }

  func enqueue(_ mutation: TimelineMutation) {
    enqueue(mutation, request: nil)
  }
}
