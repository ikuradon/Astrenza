import NostrKit

/// What a resolver job brought, for the timeline (decision 0002, "Resolvers"). Profiles are not here: a looked-up
/// kind 0 is written to the store and reaches the timeline with the stored events.
public enum ResolveResult: Hashable, Sendable {
  /// Whether an author's address names their key.
  case nip05(PublicKey, NIP05Address, NIP05Verdict)
  /// A picture is ready in the image cache's memory for this use (again, after an eviction).
  case image(String, ImageUse)
  /// A link's page was read: its preview, or `nil` when it names none (the card keeps the URL).
  case preview(String, LinkPreview?)
  /// The size of a link preview's picture, as its thumbnail decoded (announced with its `image`): the card shows the
  /// picture at its own aspect when the page did not state it.
  case pictureSize(String, PictureSize)
  /// What the user's preview server says of pictures, by their URLs: ahead of them, or of one with the copy it sent.
  case facts([String: PictureFacts])
  /// A by-id lookup ended without these notes: every relay asked answered without them (`notFound`), or it ended
  /// otherwise (`failed`). A found note is stored and reaches the timeline with the stored events.
  case notes(notFound: Set<PostName>, failed: Set<PostName>)
  /// A relay answered about these people's profiles. A newer one is stored and reaches the timeline from there.
  case profilesAsked(Set<PublicKey>)
}
