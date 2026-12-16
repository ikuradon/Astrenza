#if !canImport(Darwin)
  extension String {
    /// Foundation's `String(localized:)` where Foundation lacks it (Linux): the text as written, which is the key.
    /// Only the tests run there and no reader sees it; Apple platforms call Foundation's own initializer.
    init(localized text: String) { self = text }
  }
#endif
