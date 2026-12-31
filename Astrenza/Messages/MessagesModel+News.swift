import DirectMessages

extension MessagesModel {
  /// What the badge counts once all that is stored is opened, for a look for news while the app is away: none when that
  /// ended before (`isOver`), or while this device's messages cannot be read.
  func newMessages(isOver: () -> Bool) async -> [NewMessage] {
    guard box != nil else { return [] }
    openWaiting()
    while opening != nil {
      guard !isOver() else { return [] }
      try? await Task.sleep(for: .milliseconds(50))
    }
    await refresh()
    return conversations.flatMap(\.new)
  }
}
