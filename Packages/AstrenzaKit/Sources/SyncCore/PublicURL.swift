import Foundation

/// The URLs from the network the app may ask for over HTTPS (decision 0002, "Loads from untrusted URLs"): the rule as
/// written, without resolving the name. The loader (`PublicHTTPSLoader`) applies it, and also checks the addresses the
/// name resolves to; a row asks it to know whether a link or a picture can load at all.
public enum PublicURL {
  /// The URL as it may be asked for: HTTPS, no user information, and a public host name as written
  /// (`RouteDiscovery.isPublicHost`; a percent escape in the host is refused too). Nil otherwise.
  public static func loadable(_ url: URL) -> URL? {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
      let host = url.host(percentEncoded: true), RouteDiscovery.isPublicHost(host)
    else { return nil }
    return url
  }
}
