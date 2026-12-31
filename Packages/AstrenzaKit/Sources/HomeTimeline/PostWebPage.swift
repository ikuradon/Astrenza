import NostrKit

/// The page that shows a post, or whatever else an address names, to whoever has no Nostr app. The app itself asks it
/// nothing: only a tap opens it, in the browser.
public enum PostWebPage {
  /// `code`: a NIP-19 code, with `nostr:` before it or without, in upper case or in lower.
  public static func address(of code: String) -> String {
    let start = code.lastIndex(of: ":").map(code.index(after:)) ?? code.startIndex
    return "https://njump.me/" + code[start...].lowercased()
  }
}
