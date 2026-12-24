import Foundation
import HTTPFetch
import NostrKit
import ResolverCore
import Sync

/// What a link's page says of itself, for its card (decision 0002, "Resolvers"): from the account's preview server, or
/// read here. Then it goes through the public loader (HTTPS, public hosts, a few redirects followed, each checked, no
/// cookies), the first `maximumSize` bytes only, within `timeout`, HTML only, and nothing in it runs: `OpenGraph` reads
/// the title and the image from the bytes.
public struct LinkPreviewLoader: Sendable {
  /// YouTube names its preview after some 830 KiB of scripts.
  public static let maximumSize = 1024 * 1024
  public static let timeout: TimeInterval = 5

  public enum Outcome: Hashable, Sendable {
    /// The page was read (or cannot be): its preview, or `nil` when it names none. Not asked again.
    case read(LinkPreview?)
    /// No answer (the network, a timeout, a server error, a site that lets no server read it): asked again later.
    case failed
  }

  private let fetch: @Sendable (URL) async throws(HTTPSLoadError) -> HTTPSResource
  private let ended: @Sendable (String, Outcome) -> Void

  /// `ended`: hears how every page ended that was asked for, but not one that was cut off.
  public init(
    ended: @escaping @Sendable (String, Outcome) -> Void = { _, _ in },
    fetch: @escaping @Sendable (URL) async throws(HTTPSLoadError) -> HTTPSResource
  ) {
    self.fetch = fetch
    self.ended = ended
  }

  /// The loader the app uses: its own session with the short timeout.
  public static func standard(
    userAgent: String, ended: @escaping @Sendable (String, Outcome) -> Void
  ) -> LinkPreviewLoader {
    let loader = PublicHTTPSLoader(userAgent: userAgent, timeout: timeout)
    return LinkPreviewLoader(ended: ended) { url throws(HTTPSLoadError) in
      try await loader.loadPrefix(
        url, accept: "text/html,application/xhtml+xml", maximumSize: maximumSize,
        redirects: PublicHTTPSLoader.pictureRedirects)
    }
  }

  /// `route`: how the previews of the account that asks come here; nil: from the pages' own sites. `tapped`: the user
  /// asked for this one.
  public func preview(_ url: String, by route: PictureRoute? = nil, tapped: Bool = false) async -> Outcome {
    guard let parsed = URL(string: url), let loadable = PublicHTTPSLoader.loadableURL(parsed) else {
      return .read(nil)
    }
    let sources = route?.sources(tapped: tapped) ?? [.site]
    var outcome = Outcome.failed
    for source in sources where outcome == .failed && !Task.isCancelled {
      outcome =
        switch source {
        // Nothing else can bring what the user tapped.
        case .server: await route?.preview(of: url, insists: tapped && sources.count == 1) ?? .failed
        case .site: route?.stillAsksSite(tapped: tapped) ?? true ? await read(url, loadable) : .failed
        }
    }
    // Nowhere to ask: the page waits for a tap, or the account was left.
    if !sources.isEmpty, !Task.isCancelled { ended(url, outcome) }
    return outcome
  }

  private func read(_ url: String, _ loadable: URL) async -> Outcome {
    let page: HTTPSResource
    do {
      page = try await fetch(loadable)
    } catch {
      return Self.isTransient(error) ? .failed : .read(nil)
    }
    guard let type = page.mediaType, type == "text/html" || type == "application/xhtml+xml" else { return .read(nil) }
    // A relative image is the answering page's, not a shortened link's.
    return .read(OpenGraph.preview(html: Array(page.body), pageURL: page.url?.absoluteString ?? url))
  }

  static func isTransient(_ error: HTTPSLoadError) -> Bool {
    switch error {
    case .network, .timedOut: true
    case .status(let code): code >= 500 || code == 429
    case .notHTTPS, .notAPublicHost, .redirectRefused, .tooLarge: false
    }
  }
}

/// The verdict from a NIP-05 lookup (decision 0002, "Resolvers"): verified only when the document names this
/// author; a document that names no one or someone else, or an address that cannot be asked, is not verified; no
/// answer gives no verdict (asked again later).
enum NIP05Check {
  static func verdict(
    for author: PublicKey, _ result: Result<NIP05Resolution, NIP05LookupError>
  ) -> NIP05Verdict? {
    switch result {
    case .success(let resolution): return resolution.publicKey == author ? .verified : .notVerified
    case .failure(let error):
      switch error {
      case .network, .timedOut: return nil
      // A server that refuses this client, or has too much to do, said nothing of the address.
      case .status(let code) where code != 404 && code != 410: return nil
      case .notAPublicHost, .redirectRefused, .notHTTPS, .status, .tooLarge, .invalidDocument, .nameNotFound,
        .otherKey:
        return .notVerified
      }
    }
  }
}
