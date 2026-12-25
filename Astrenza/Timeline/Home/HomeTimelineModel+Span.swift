import Foundation
import HomeTimeline
import TimelineSources

// MARK: - The span between the window's stretches

extension HomeTimelineModel {
  /// The scan row's reason line after a read of its posts failed: the row stays, tappable again.
  static let scanProblem = String(localized: "These posts could not be read. Tap to try again.")

  /// The scan row's page, the span's counts and the unread range's count are read from the feed's store, never fetched:
  /// the posts between the window's stretches are stored already. A count that cannot be read leaves the one shown; the
  /// next change to the span or the range reads it again.
  static func readSpan(of source: HomeTimelineSource, from feed: HomeFeed) {
    source.scanLoadRequested = { [weak source] request in
      Task {
        do {
          let read = try await feed.scan(request)
          source?.scanLoaded(read)
        } catch {
          source?.scanFailed(scanProblem)
        }
      }
    }
    source.spanCountsRequested = { [weak source] request in
      Task {
        guard let counts = try? await feed.spanCounts(request) else { return }
        source?.spanCounted(counts, for: request)
      }
    }
    source.rangeCountRequested = { [weak source] request in
      Task {
        guard let count = try? await feed.rangeCount(request) else { return }
        source?.rangeCounted(count, for: request)
      }
    }
  }
}
