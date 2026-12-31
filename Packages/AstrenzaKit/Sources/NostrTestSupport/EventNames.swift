import NostrKit

#if DEBUG
  extension Event {
    /// What a post that quotes this one by its id names it by.
    public var postName: PostName { .id(id) }
  }
#endif
