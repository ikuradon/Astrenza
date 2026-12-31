import HomeTimeline
import NostrKit
import Observation

/// The pinned posts behind the one above a profile's posts (docs/spec.md, "Profile"), as a screen of their own lists
/// them: the newest pin first.
@MainActor @Observable
public final class PinnedPostsSource: PostRowsSource {
  public private(set) var pins: [EventID] = []

  override var drawn: [EventID] { pins }

  /// What is pinned now, by the rules this list has. A post muted while it shows stays, dimmed.
  public func take(_ read: ProfilePins) {
    // The posts of somebody muted are one line each until a tap, as on their profile.
    materializer.collapsesMuted = read.page.events.contains { mutes.people.contains($0.pubkey) }
    let behind = read.page.events.dropFirst()
    _ = materializer.ingest(Array(behind), context: read.page.context, muted: read.page.muted.ids)
    let listed = Set(pins).union(behind.map(\.id)).subtracting(read.page.events.prefix(1).map(\.id))
    pins = read.order.filter { listed.contains($0) && materializer.post($0) != nil }
    windowChanged()
  }

  override func leaves(_ id: EventID) { pins.removeAll { $0 == id } }

  /// A card here waits for this note.
  public func waitsForCard(_ event: Event) -> Bool { materializer.waitsForCard(event) }
}
