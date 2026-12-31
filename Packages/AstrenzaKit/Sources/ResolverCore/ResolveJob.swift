import NostrKit

/// What a picture is for: it sizes the thumbnail and caps the download. While pictures wait for a tap (R7), every use
/// does: a box shows what the cache holds and downloads only after a tap on it (`ResolveScheduler.mayDownload(_:)`).
public enum ImageUse: Hashable, Sendable {
  /// An author's avatar (a small thumbnail).
  case avatar
  /// A NIP-30 custom emoji (a small thumbnail).
  case emoji
  /// The picture of a post's single media box.
  case media
  /// A picture in one cell of a post's media grid of two to four. A cell is at most half the box's width, so its
  /// thumbnail is smaller than a single box's.
  case mediaCell
  /// The picture of a link preview (in mobile data mode the tap on the card allows its page, and the resolver shell
  /// allows the picture when the read page names one).
  case preview
}

/// One thing a resolver fetches for the rows on screen and near it.
public enum ResolveJob: Hashable, Sendable {
  /// An author's newest kind 0, looked up on relays and written to the store (batched: `lookUpProfiles`).
  case profile(PublicKey)
  /// The same of somebody whose stored one was asked for long ago. The rows need nothing: it waits until nothing else is
  /// on its way.
  case freshProfile(PublicKey)
  /// Whether the NIP-05 address an author's kind 0 names points to their key.
  case nip05(PublicKey, address: NIP05Address)
  /// A picture by URL, for a use.
  case image(String, ImageUse)
  /// A link preview (Open Graph title and image) by URL.
  case preview(String)
  /// The size and the blurhash of the picture at a URL, ahead of it (batched: `lookUpFacts`). Only the user's own
  /// preview server is asked: without one nobody wants this job.
  case facts(String)
  /// A quoted or reposted note the store does not hold, looked up by id, or an article by its address, and written to
  /// the store (batched: `lookUpNotes`).
  case note(PostName)

  /// Jobs of one class share a concurrency limit.
  public enum Kind: Hashable, Sendable, CaseIterable {
    case profile, freshProfile, nip05, image, preview, facts, note
  }

  public var kind: Kind {
    switch self {
    case .profile: .profile
    case .freshProfile: .freshProfile
    case .nip05: .nip05
    case .image: .image
    case .preview: .preview
    case .facts: .facts
    case .note: .note
    }
  }

  public var checksAddress: Bool { kind == .nip05 }

  /// Where pictures wait for a tap it does not even start without one (R7): a link page, which only the network can
  /// read, and what is asked ahead of a picture. Pictures start, but take only what the cache holds (`ResolveScheduler.mayDownload(_:)`); a note's lookup
  /// starts in mobile data mode, on the open sessions only, until a tap allows the full plan.
  public var startsOnlyByTap: Bool {
    switch self {
    case .preview, .facts: true
    case .image, .profile, .freshProfile, .nip05, .note: false
    }
  }

  /// Whether it starts only while the list rests. A picture and a name are wanted as soon as their row shows. What a
  /// page, an address or a quoted note says is for somebody who reads, and each question goes to a site or a relay.
  public var waitsForRest: Bool {
    switch self {
    case .image, .profile: false
    case .preview, .facts, .note, .nip05, .freshProfile: true
    }
  }
}
