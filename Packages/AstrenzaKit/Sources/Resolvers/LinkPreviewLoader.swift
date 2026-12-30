import Foundation
import HTTPFetch
import NostrKit
import RelayCore
import ResolverCore
import Sync

/// What a link's page says of itself, for its card (decision 0002, "Resolvers"): from the account's preview server, or
/// read here. Then it goes through the public loader (HTTPS, public hosts, a few redirects followed, each checked, no
/// cookies), the first `maximumSize` bytes only, within `timeout`, HTML only, and nothing in it runs: `OpenGraph` reads
/// the title and the image from the bytes, once `PageText` made UTF-8 of them.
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
    userAgent: String, meter: DataUseMeter? = nil, ended: @escaping @Sendable (String, Outcome) -> Void
  ) -> LinkPreviewLoader {
    let loader = PublicHTTPSLoader(userAgent: userAgent, timeout: timeout, meter: meter?.of(.pictures))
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
    let text = PageText.utf8(Array(page.body), charset: page.charset, decode: Self.text)
    return .read(OpenGraph.preview(html: text, pageURL: page.url?.absoluteString ?? url))
  }

  /// `bytes` read with the system's table of `charset`. Lossy: a strict conversion returns nothing for a page that ends
  /// within a character, as one cut at `maximumSize` can.
  private static func text(in charset: String, of bytes: [UInt8]) -> String? {
    let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
    guard encoding != kCFStringEncodingInvalidId else { return nil }
    var text: NSString?
    _ = NSString.stringEncoding(
      for: Data(bytes),
      encodingOptions: [
        .suggestedEncodingsKey: [CFStringConvertEncodingToNSStringEncoding(encoding)],
        .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true, .lossySubstitutionKey: "\u{FFFD}",
      ], convertedString: &text, usedLossyConversion: nil)
    return text as String?
  }

  static func isTransient(_ error: HTTPSLoadError) -> Bool {
    switch error {
    case .network, .timedOut: true
    case .status(let code): code >= 500 || code == 429
    case .notHTTPS, .notAPublicHost, .redirectRefused, .tooLarge: false
    }
  }
}

/// The verdict from a NIP-05 lookup (decision 0002, "Resolvers"): verified only when the document names this author, and
/// not verified when the server names somebody else or no one. A document the app did not read may well name the author:
/// no verdict.
enum NIP05Check {
  static func verdict(
    for author: PublicKey, _ result: Result<NIP05Resolution, NIP05LookupError>
  ) -> NIP05Verdict? {
    switch result {
    case .success(let resolution): return resolution.publicKey == author ? .verified : .notVerified
    case .failure(let error):
      switch error {
      case .status(404), .status(410), .invalidDocument, .nameNotFound, .otherKey: return .notVerified
      case .network, .timedOut, .status, .tooLarge, .notAPublicHost, .redirectRefused, .notHTTPS: return nil
      }
    }
  }

  /// Without a verdict: asked again after a while, or not by this list when the answer would be the same.
  static func ending(_ result: Result<NIP05Resolution, NIP05LookupError>) -> ResolveJobEnding {
    switch result {
    case .failure(.tooLarge), .failure(.notAPublicHost), .failure(.redirectRefused), .failure(.notHTTPS): .refused
    default: .failed
    }
  }
}
