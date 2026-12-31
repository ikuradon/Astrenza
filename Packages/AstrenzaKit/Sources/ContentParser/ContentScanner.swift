import NostrKit

/// One left-to-right pass over the content (decision 0002, "Content parser"). It walks characters, so every range
/// falls on a character boundary, and each position is looked at a bounded number of times: a run that fails as a
/// token is skipped whole, never scanned again from each of its characters.
struct ContentScanner {
  private enum Match {
    case token(Range<String.Index>, ContentPart.Kind)
    /// Not a token: the characters up to here stay text and are not looked at again.
    case skip(to: String.Index)
  }

  let text: String
  let context: ContentContext
  let limits: ContentLimits
  private(set) var parts: [ContentPart] = []
  private(set) var isComplete = true
  private var attachments: [[UInt8]: MediaAttachment] = [:]
  private let hints: ReferenceHints
  private var seenMedia = Set<[UInt8]>()
  private var cards = Set<[UInt8]>()
  /// There are more links than became cards (`ContentLimits.cards`).
  private(set) var hasMoreLinks = false
  private var listed: ListedURLs
  private var tokens = 0
  /// Characters looked at, counted where a loop moves past one: tests show the scan stays linear in the text.
  var steps: Int { ownSteps + listed.steps }
  private var ownSteps = 0
  private var drawn = 0
  private var distinct = Set<String>()
  /// Where the parsed region ends, and whether that is the end of the text.
  private var end: String.Index
  private var isWholeText: Bool

  init(text: String, context: ContentContext, limits: ContentLimits) {
    self.text = text
    self.context = context
    self.limits = limits
    end = Self.parseEnd(of: text, bytes: limits.contentBytes)
    isWholeText = end == text.endIndex
    hints = ReferenceHints(context, limits: limits)
    var listedURLs: [[UInt8]] = []
    for attachment in context.attachments where attachments[Array(attachment.url.utf8)] == nil {
      let bytes = Array(attachment.url.utf8)
      attachments[bytes] = attachment
      if Self.isWebURL(attachment.url, limits: limits), !Self.isWholeURLRun(bytes) || !Self.hasRunAuthority(bytes) {
        listedURLs.append(bytes)
      }
    }
    listed = ListedURLs(listedURLs, budget: limits.contentBytes)
  }

  mutating func scan() {
    isComplete = isWholeText
    var pending = text.startIndex
    var index = text.startIndex
    var previous: Character?
    while index < end {
      ownSteps += 1
      guard tokens < limits.tokens else {
        isComplete = false
        break
      }
      let character = text[index]
      switch match(at: index, character, after: previous) {
      case .token(let range, let kind)?:
        appendText(pending..<range.lowerBound)
        parts.append(ContentPart(range: range, kind: kind))
        tokens += 1
        previous = text[text.index(before: range.upperBound)]
        index = range.upperBound
        pending = index
      case .skip(let upper)?:
        previous = text[text.index(before: upper)]
        index = upper
      case nil:
        previous = character
        index = text.index(after: index)
      }
    }
    appendText(pending..<text.endIndex)
  }

  /// The attachments whose URL no media part of the text holds, each URL once, web URLs only.
  mutating func unseenAttachments(_ list: [MediaAttachment]) -> [WebLink] {
    list.compactMap { attachment in
      let key = Array(attachment.url.utf8)
      guard Self.isWebURL(attachment.url, limits: limits), seenMedia.insert(key).inserted else { return nil }
      return WebLink(
        url: attachment.url, kind: Self.isVideo(attachment.url, attachment) ? .video : .image,
        attachment: attachment, isRepeat: false, isCard: false)
    }
  }

  private mutating func appendText(_ range: Range<String.Index>) {
    guard !range.isEmpty else { return }
    parts.append(ContentPart(range: range, kind: .text))
  }

  private mutating func match(at index: String.Index, _ character: Character, after previous: Character?) -> Match? {
    switch character.singleByte {
    case UInt8(ascii: "h"), UInt8(ascii: "H"): webURL(at: index, after: previous)
    case UInt8(ascii: "n"), UInt8(ascii: "N"): reference(at: index)
    case UInt8(ascii: "#"): hashtag(at: index, after: previous)
    case UInt8(ascii: ":"): emoji(at: index)
    default: character == "＃" ? hashtag(at: index, after: previous) : nil
    }
  }

  // MARK: Web URLs

  /// `http://` or `https://` (any case) after a character that cannot be part of a scheme, an authority that starts
  /// with a letter, a digit or `[`, then ASCII URL characters; trailing punctuation and unbalanced closing brackets
  /// are left out.
  private mutating func webURL(at index: String.Index, after previous: Character?) -> Match? {
    if let byte = previous?.singleByte, byte.isASCIIAlphanumeric || "+-.".utf8.contains(byte) { return nil }
    guard let afterScheme = matchASCII("https://", at: index) ?? matchASCII("http://", at: index) else { return nil }
    if let listedEnd = listed.match(in: text, at: index, end: end) {
      if listedEnd.upperBound == end && !isWholeText { return .skip(to: end) }
      return .token(index..<listedEnd.lowerBound, .url(classify(String(text[index..<listedEnd.lowerBound]))))
    }
    // The authority is checked before the run is scanned, not after: otherwise each scheme of a long run of schemes
    // with a bad authority (`https:///https:///...`) would scan the rest of the run again.
    guard afterScheme < end, let first = text[afterScheme].singleByte, Self.startsAuthority(first) else { return nil }
    var runEnd = afterScheme
    var inAuthority = true
    while runEnd < end, let byte = text[runEnd].singleByte, Self.isURLByte(byte) {
      ownSteps += 1
      if "/?#".utf8.contains(byte) { inAuthority = false }
      runEnd = text.index(after: runEnd)
    }
    // A run cut by the parsed region's end may go on past it: its real end is unknown.
    if runEnd == end && !isWholeText { return .skip(to: runEnd) }
    if text.utf8.distance(from: index, to: runEnd) > limits.urlBytes { return .skip(to: runEnd) }
    if runEnd < end, let cutEnd = cutAddressEnd(from: index, cutAt: runEnd, inAuthority: inAuthority) {
      return .skip(to: cutEnd)
    }
    // The run is ASCII, so its byte offsets are character offsets.
    let urlEnd = text.utf8.index(index, offsetBy: Self.trimmedLength(Array(text.utf8[index..<runEnd])))
    return .token(index..<urlEnd, .url(classify(String(text[index..<urlEnd]))))
  }

  /// Where an address that a character a URL cannot hold cuts at `runEnd` ends, when its cut start is not what the
  /// author linked: a cut by `cutsAddress`, a host cut by a Latin, Greek or Cyrillic letter, or a picture or video
  /// address cut by a letter, mark or digit that is not ASCII. That last one is a run that is no media address and,
  /// with what follows (letters, marks and digits of any script, URL characters but `:`) less what a URL leaves out at
  /// its end, has a picture or video extension (`https://.../IMG_写真.jpg`); a link followed by Japanese text, or a
  /// picture followed by any text, keeps its address.
  private mutating func cutAddressEnd(
    from index: String.Index, cutAt runEnd: String.Index, inAuthority: Bool
  ) -> String.Index? {
    let next = text[runEnd]
    if Self.cutsAddress(next, after: text[text.index(before: runEnd)]) { return runEnd }
    if inAuthority && Self.continuesAlphabeticHost(next) { return runEnd }
    guard next.singleByte == nil, Self.isLetterMarkOrDigit(next), !Self.isMediaPath(text[index..<runEnd]) else {
      return nil
    }
    var restEnd = runEnd
    var kept = runEnd
    while restEnd < end, Self.continuesCutAddress(text[restEnd]) {
      ownSteps += 1
      let byte = text[restEnd].singleByte
      restEnd = text.index(after: restEnd)
      if !(byte.map(Self.isLeftOutAtTheEnd) ?? false) { kept = restEnd }
    }
    return Self.isMediaPath(text[index..<kept]) ? restEnd : nil
  }

  private mutating func classify(_ url: String) -> WebLink {
    let key = Array(url.utf8)
    let attachment = attachments[key]
    let pathExtension = Self.pathExtension(url)
    let isMedia = attachment != nil || Self.isMediaExtension(pathExtension)
    guard isMedia else {
      let isFirst = !cards.contains(key)
      let isCard = isFirst && cards.count < limits.cards
      if isCard { cards.insert(key) } else if isFirst { hasMoreLinks = true }
      return WebLink(url: url, kind: .link, attachment: nil, isRepeat: false, isCard: isCard)
    }
    return WebLink(
      url: url, kind: Self.isVideo(url, attachment) ? .video : .image, attachment: attachment,
      isRepeat: !seenMedia.insert(key).inserted, isCard: false)
  }

  // MARK: nostr: references

  /// One or more `nostr:` schemes (any case; a doubled scheme is a common paste mistake) and a NIP-19 entity. An
  /// `nsec` is never decoded. A failed reference skips to its last scheme's colon, where a shortcode may still start.
  private mutating func reference(at index: String.Index) -> Match? {
    var cursor = index
    var lastColon: String.Index?
    while let afterScheme = matchASCII("nostr:", at: cursor) {
      lastColon = text.index(before: afterScheme)
      cursor = afterScheme
    }
    guard let lastColon else { return nil }
    var runEnd = cursor
    while runEnd < end, let byte = text[runEnd].singleByte, byte.isASCIIAlphanumeric {
      ownSteps += 1
      runEnd = text.index(after: runEnd)
    }
    let entity = text[cursor..<runEnd]
    guard !entity.isEmpty, !(runEnd == end && !isWholeText), !Self.isPrivateKeyPrefix(entity),
      text.utf8.distance(from: index, to: runEnd) <= limits.referenceBytes,
      let decoded = try? NIP19Entity(bech32: String(entity))
    else { return .skip(to: lastColon) }
    return .token(
      index..<runEnd,
      .reference(NostrReference(entity: decoded, relays: hints.relays(for: decoded), isQuoteCard: false)))
  }

  // MARK: Hashtags

  /// `#` or `＃` after the start, a space or a character that is no letter, mark, digit, `_`, `&`, `/` or `#`; then
  /// letters, marks, digits and `_` of any script, at least one of them neither a digit nor `_`, up to where a
  /// `nostr:` URI begins, or a web URL after a character that is not ASCII.
  private mutating func hashtag(at index: String.Index, after previous: Character?) -> Match? {
    guard Hashtag.mayBegin(after: previous) else { return nil }
    let start = text.index(after: index)
    var cursor = start
    var hasLetter = false
    while cursor < end, Self.isHashtagCharacter(text[cursor]), !tokenBegins(inHashtagAt: cursor, from: start) {
      ownSteps += 1
      if !Self.isDigitOrUnderscore(text[cursor]) { hasLetter = true }
      cursor = text.index(after: cursor)
    }
    guard cursor > start, hasLetter else { return nil }
    // A private key is never a part or a tag.
    if Self.isPrivateKeyPrefix(text[start..<cursor]) { return .skip(to: cursor) }
    if cursor == end && !isWholeText { return .skip(to: cursor) }
    guard text.utf8.distance(from: index, to: cursor) <= limits.hashtagBytes else { return .skip(to: cursor) }
    return .token(index..<cursor, .hashtag(Hashtag(name: String(text[start..<cursor]))))
  }

  /// A `nostr:` URI, or a web URL after a character that is not ASCII (`#写真https://...`), begins at `cursor`: a
  /// letter run would otherwise swallow its scheme and lose the reference or the URL.
  private mutating func tokenBegins(inHashtagAt cursor: String.Index, from start: String.Index) -> Bool {
    switch text[cursor].singleByte {
    case UInt8(ascii: "n"), UInt8(ascii: "N"):
      return referenceBegins(at: cursor)
    case UInt8(ascii: "h"), UInt8(ascii: "H"):
      guard cursor > start, text[text.index(before: cursor)].singleByte == nil,
        let afterScheme = matchASCII("https://", at: cursor) ?? matchASCII("http://", at: cursor), afterScheme < end,
        let first = text[afterScheme].singleByte
      else { return false }
      return Self.startsAuthority(first)
    default:
      return false
    }
  }

  /// One or more `nostr:` schemes (any case) and the start of an entity that may be a reference (`npub1`, `nprofile1`,
  /// `note1`, `nevent1`, `naddr1`, any case). `#Nostr: text` keeps its hashtag.
  private mutating func referenceBegins(at index: String.Index) -> Bool {
    var cursor = index
    var schemes = 0
    while let afterScheme = matchASCII("nostr:", at: cursor) {
      cursor = afterScheme
      schemes += 1
    }
    guard schemes > 0 else { return false }
    for prefix in Self.referencePrefixes where matchASCII(prefix, at: cursor) != nil { return true }
    return false
  }

  // MARK: Custom emoji

  /// `:shortcode:` whose shortcode the event's `emoji` tags name, the first `emojiDrawn` of the first
  /// `emojiDistinct` shortcodes. Anything else leaves the colon as text, and the next colon may start one.
  private mutating func emoji(at index: String.Index) -> Match? {
    guard !context.emoji.isEmpty, drawn < limits.emojiDrawn else { return nil }
    let start = text.index(after: index)
    var close = start
    while close < end, let byte = text[close].singleByte, Self.isShortcodeByte(byte) {
      ownSteps += 1
      close = text.index(after: close)
    }
    guard close > start, close < end, text[close] == ":" else { return nil }
    let shortcode = String(text[start..<close])
    // `via:nostr:note1...` is a reference even when the event has an emoji named `nostr`.
    if shortcode.utf8.count == 5, referenceBegins(at: start) { return nil }
    guard let url = context.emoji[shortcode], distinct.contains(shortcode) || distinct.count < limits.emojiDistinct
    else { return nil }
    distinct.insert(shortcode)
    drawn += 1
    return .token(index..<text.index(after: close), .emoji(shortcode: shortcode, url: url))
  }

  // MARK: Characters

  /// The index after `lowercase` (ASCII) at `index`, matched in any case, within the parsed region.
  private mutating func matchASCII(_ lowercase: String, at index: String.Index) -> String.Index? {
    var cursor = index
    for expected in lowercase.utf8 {
      ownSteps += 1
      guard cursor < end, let byte = text[cursor].singleByte, byte.asciiLowercased == expected else { return nil }
      cursor = text.index(after: cursor)
    }
    return cursor
  }
}
