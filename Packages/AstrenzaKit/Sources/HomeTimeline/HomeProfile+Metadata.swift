import NostrKit
import ZapCore

extension HomeProfile {
  public init(_ metadata: ProfileMetadata, emoji: [String: String] = [:], takesZaps: Bool = false) {
    self.init(
      name: metadata.shownName, picture: metadata.picture, banner: metadata.banner,
      nip05: metadata.nip05.flatMap(NIP05Address.init), emoji: emoji,
      handle: metadata.displayName == nil ? nil : metadata.name, takesZaps: takesZaps)
  }

  /// A stored kind 0's, with all a row draws of it; `metadata` is what it says.
  public init(_ metadata: ProfileMetadata, of event: Event) {
    // Most profiles name none, and theirs need no second read.
    let takesZaps = event.content.contains("lud") && LightningAddress(profile: event.content) != nil
    self.init(metadata, emoji: event.customEmojiByShortcode.mapValues(\.imageURL), takesZaps: takesZaps)
  }
}
