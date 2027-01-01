import Foundation

/// A site that shows a post, or whatever else a NIP-19 code names, to whoever has no Nostr app (docs/spec.md, "Links").
/// The app itself asks it nothing: only a tap opens it, in a browser.
public enum WebViewer: String, CaseIterable, Sendable {
  case njump, nostter, jumble, primal
  /// An address of one's own (`WebPages.address`).
  case own

  /// As the site writes it, in every language. Nil for one's own.
  public var name: String? {
    switch self {
    case .njump: "njump.me"
    case .nostter: "nostter"
    case .jumble: "Jumble"
    case .primal: "Primal"
    case .own: nil
    }
  }

  /// The page of `code` there: a NIP-19 code, with `nostr:` before it or without, in upper case or in lower. For one's
  /// own it is njump.me's, which opens until that address is valid (`WebPages.page(of:)`).
  public func address(of code: String) -> String {
    let start =
      switch self {
      case .njump, .own: "https://njump.me/"
      case .nostter: "https://nostter.app/"
      case .jumble: "https://jumble.social/"
      case .primal: Self.isArticle(code) ? "https://primal.net/a/" : "https://primal.net/e/"
      }
    return start + Self.bare(code)
  }

  /// The code goes by an address (`naddr`), which of all posts only articles have.
  public static func isArticle(_ code: String) -> Bool { bare(code).hasPrefix("naddr1") }

  fileprivate static func bare(_ code: String) -> String {
    let start = code.lastIndex(of: ":").map(code.index(after:)) ?? code.startIndex
    return code[start...].lowercased()
  }
}

/// Where "Open in browser" leads, for posts or for articles: the site, and what was typed for one's own.
public struct WebPages: Equatable, Sendable {
  public var viewer: WebViewer
  /// Kept as it was typed, also while another site is chosen.
  public var address: String

  public init(viewer: WebViewer = .njump, address: String = "") {
    (self.viewer, self.address) = (viewer, address)
  }

  public func page(of code: String) -> URL? {
    if viewer == .own, let page = Self.own(address, of: code) { return page }
    return URL(string: viewer.address(of: code))
  }

  /// The page of `code` at the address somebody typed; nil while that is no address of a site.
  ///
  /// It needs no `PublicURL`: the browser opens it, never the app.
  public static func own(_ typed: String, of code: String) -> URL? {
    let code = WebViewer.bare(code)
    let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.contains(where: \.isWhitespace) else { return nil }
    var address = typed.contains("://") ? typed : "https://" + typed
    if let other = address.firstRange(of: /(?:note|nevent|naddr|npub|nprofile)1[a-z0-9]{6,}/) {
      // Copied from that site, with the post that was open there.
      address.replaceSubrange(other, with: code)
    } else if address.contains("%s") {
      address.replace("%s", with: code)
    } else {
      address += ["/", "=", "#"].contains(where: address.hasSuffix) ? code : "/" + code
    }
    guard let page = URL(string: address), page.scheme?.lowercased() == "https", page.user == nil,
      page.password == nil, let host = page.host()?.lowercased(), host.split(separator: ".").count > 1,
      !host.contains(code)
    else { return nil }
    return page
  }
}
