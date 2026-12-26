import NostrKit
import ResolverCore

/// What the home rows ask the resolvers for (decision 0002, "Resolvers"): the jobs of the rows on screen and of the rows
/// within a few screens, less the jobs that already succeeded while their rows stayed in that window.
///
/// A picture job is wanted while its thumbnail is not in the cache's memory, and the cache evicts the least recently
/// used thumbnail past its budget. Asking again for every picture the cache evicted would never end when the window's
/// pictures do not all fit: each load evicts another wanted picture, its result changes a row, and the changed row
/// sends the window again. So a job that succeeded is not asked for again while a row of the window still draws its
/// result; it is asked for again when a row that draws it scrolls into view, or after it left the window.
public struct HomeResolveWindow: Sendable {
  /// Jobs that succeeded, while a row of the window still draws them.
  public private(set) var delivered: Set<ResolveJob> = []
  /// The rows on screen when the jobs were last listed.
  private var shown: Set<EventID> = []

  public init() {}

  /// The jobs of the rows on screen (`visible`) and of the rows within a few screens (`ahead`), each in the rows'
  /// order (`HomePost.resolveJobs`), less the jobs delivered to rows that stayed in the window. The server of an
  /// address (NIP-05) learns who asks about whom, so it is asked for the rows on screen only.
  public mutating func jobs(
    visible: [HomePost], ahead: [HomePost], ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool
  ) -> (visible: [ResolveJob], ahead: [ResolveJob]) {
    let drawn = Set((visible + ahead).flatMap { $0.resolveJobs(ready: { _, _ in false }, loadable: loadable) })
    delivered.formIntersection(drawn)
    // The rows ahead first: `ready` reads the cache, which keeps the pictures read last, so the rows on screen are read
    // last and their pictures are the last the cache evicts for a load ahead.
    let aheadJobs = ahead.flatMap { $0.resolveJobs(ready: ready, loadable: loadable) }.filter {
      !delivered.contains($0) && !$0.checksAddress
    }
    var visibleJobs: [ResolveJob] = []
    for post in visible {
      let jobs = post.resolveJobs(ready: ready, loadable: loadable)
      if !shown.contains(post.id) { delivered.subtract(jobs) }
      visibleJobs += jobs.filter { !delivered.contains($0) }
    }
    shown = Set(visible.map(\.id))
    return (visibleJobs, aheadJobs)
  }

  /// What the resolvers brought: each result's job succeeded.
  public mutating func received(_ results: [ResolveResult]) {
    for result in results {
      switch result {
      case .image(let url, let use): delivered.insert(.image(url, use))
      case .preview(let url, _): delivered.insert(.preview(url))
      case .nip05(let author, let address, _): delivered.insert(.nip05(author, address: address))
      // A note not found or failed is still wanted: the scheduler holds it back for its wait after a failure. A found
      // one fills its cards from the store, which then want no lookup.
      case .notes: continue
      // No picture is there with it.
      case .pictureSize, .facts, .profilesAsked: continue
      }
    }
  }
}
