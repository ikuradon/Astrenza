/// Generates synthetic events deterministically from a seed. Each id prefix gets its own stream, so
/// top inserts and gap fills do not change the initial timeline for the same seed.
public struct SyntheticEventFactory: Sendable {
  public let idPrefix: String
  private var generator: SeededGenerator
  private let authors: [SyntheticAuthor]
  private var nextIndex = 0

  public init(seed: UInt64, idPrefix: String, authors: [SyntheticAuthor]) {
    precondition(!authors.isEmpty, "author pool must not be empty (seed \(seed))")
    self.idPrefix = idPrefix
    var salt: UInt64 = 0
    for scalar in idPrefix.unicodeScalars { salt = salt &* 31 &+ UInt64(scalar.value) }
    self.generator = SeededGenerator(seed: seed).fork(0x1000 &+ salt)
    self.authors = authors
  }

  public mutating func makeEvents(count: Int) -> [SyntheticEvent] {
    (0..<count).map { _ in makeEvent() }
  }

  public mutating func makeEvent() -> SyntheticEvent {
    let number = String(nextIndex)
    let id = TimelineRowID(idPrefix + String(repeating: "0", count: max(0, 5 - number.count)) + number)
    nextIndex += 1
    let author = generator.pick(authors)
    let counts = ActionCounts(
      replies: generator.int(in: 0...40), reposts: generator.int(in: 0...200), reactions: generator.int(in: 0...999),
      zapSats: generator.int(in: 0...99_999))
    if generator.chance(0.06) {
      return SyntheticEvent(
        id: id, kind: .repost(target: generator.pick(authors)), author: author, replyTo: nil,
        body: TextBody(segments: [], isLong: false), contentWarning: nil, media: nil, linkPreview: nil, quote: nil,
        finalCounts: counts)
    }
    let replyTo = generator.chance(0.3) ? generator.pick(authors) : nil
    let isLong = generator.chance(0.15)
    var segments = makeText(words: isLong ? generator.int(in: 70...160) : generator.int(in: 3...30))
    if generator.chance(0.3) {
      insert(.customEmoji(shortcode: generator.pick(Self.emojiShortcodes)), into: &segments)
    }
    if generator.chance(0.3) {
      insert(.mention(generator.pick(authors)), into: &segments)
    }
    var quote: QuoteReference?
    let quoteRoll = generator.unit()
    if quoteRoll < 0.12 || (quoteRoll < 0.2 && !isLong) {
      let source: QuoteSource = quoteRoll < 0.12 ? .quote : .inlineReference
      quote = QuoteReference(
        source: source, author: generator.pick(authors), authorIsMuted: generator.chance(0.3),
        isLong: generator.chance(0.5))
      if source == .inlineReference && generator.chance(0.5) {
        // `nostr:` URIs are whitespace-separated in real content.
        segments.append(.text(" "))
        segments.append(.noteLink("nostr:note1\(hex(8))"))
      }
    }
    let media = makeMedia()
    let linkPreview =
      generator.chance(0.15)
      ? LinkPreview(url: "https://example.com/\(hex(6))", fetchFails: generator.chance(0.2)) : nil
    if let linkPreview { segments.append(.text(" \(linkPreview.url)")) }
    let contentWarning = generator.chance(0.06) ? generator.pick(["spoiler", "nsfw", "politics"]) : nil
    return SyntheticEvent(
      id: id, kind: .note, author: author, replyTo: replyTo, body: TextBody(segments: segments, isLong: isLong),
      contentWarning: contentWarning, media: media, linkPreview: linkPreview, quote: quote, finalCounts: counts)
  }

  private mutating func makeMedia() -> MediaAttachment? {
    let roll = generator.unit()
    if roll < 0.25 {
      let kind: MediaKind = generator.chance(0.5) ? .image : .video
      let dim = generator.chance(0.6) ? generator.pick(Self.dimensions) : nil
      return .single(kind: kind, dim: dim)
    }
    if roll < 0.33 {
      return .gallery(count: generator.int(in: 2...4))
    }
    return nil
  }

  private mutating func makeText(words: Int) -> [BodySegment] {
    var text = ""
    for index in 0..<words {
      if index > 0 { text += " " }
      text += generator.pick(Self.lexicon)
    }
    return [.text(text)]
  }

  private mutating func insert(_ segment: BodySegment, into segments: inout [BodySegment]) {
    guard case .text(let text) = segments.first, segments.count == 1 else {
      segments.append(.text(" "))
      segments.append(segment)
      return
    }
    let words = text.split(separator: " ", omittingEmptySubsequences: false)
    let cut = generator.int(in: 0...words.count)
    let head = words[..<cut].joined(separator: " ")
    let tail = words[cut...].joined(separator: " ")
    segments = [.text(head.isEmpty ? "" : head + " "), segment, .text(tail.isEmpty ? "" : " " + tail)]
  }

  private mutating func hex(_ count: Int) -> String {
    let digits = Array("0123456789abcdef")
    return String((0..<count).map { _ in digits[generator.int(in: 0...15)] })
  }

  static let lexicon = [
    "nostr", "relay", "note", "zap", "timeline", "morning", "coffee", "build", "swift", "layout", "scroll",
    "anchor", "post", "reply", "photo", "today", "weekend", "the", "a", "and", "of", "to", "is", "with",
    "interoperability", "decentralised", "keys", "client", "sats", "lightning", "garden", "train", "music",
  ]

  static let emojiShortcodes = ["pepe", "nostrich", "zap", "fire", "sats", "heart"]

  static let dimensions = [
    MediaDimension(width: 1_080, height: 1_350), MediaDimension(width: 1_920, height: 1_080),
    MediaDimension(width: 1_000, height: 1_000), MediaDimension(width: 750, height: 1_334),
    MediaDimension(width: 3_000, height: 1_000),
  ]
}

/// The initial synthetic timeline for a seed: `count` events with one gap row in the middle, plus the
/// factories for top inserts and gap fills.
public struct SyntheticTimeline: Sendable {
  /// Plan 4.5 d: 10k events.
  public static let defaultEventCount = 10_000

  public let seed: UInt64
  public let authors: [SyntheticAuthor]
  /// Initial rows, newest first. Contains exactly one gap row (`gapID`) in the middle.
  public let events: [SyntheticEvent]
  public let gapID: TimelineRowID
  /// Source of events inserted at the top.
  public var topInserts: SyntheticEventFactory
  /// Source of events inserted when the gap loads.
  public var gapFill: SyntheticEventFactory

  public init(seed: UInt64, count: Int = SyntheticTimeline.defaultEventCount) {
    precondition(count >= 2, "a timeline needs at least two events (seed \(seed))")
    self.seed = seed
    let authors = Self.makeAuthors(seed: seed)
    self.authors = authors
    var initial = SyntheticEventFactory(seed: seed, idPrefix: "e", authors: authors)
    var events = initial.makeEvents(count: count)
    let gapID = TimelineRowID("gap-0")
    let gap = SyntheticEvent(
      id: gapID, kind: .gap, author: authors[0], replyTo: nil, body: TextBody(segments: [], isLong: false),
      contentWarning: nil, media: nil, linkPreview: nil, quote: nil, finalCounts: .zero)
    events.insert(gap, at: count / 2)
    self.events = events
    self.gapID = gapID
    self.topInserts = SyntheticEventFactory(seed: seed, idPrefix: "t", authors: authors)
    self.gapFill = SyntheticEventFactory(seed: seed, idPrefix: "g", authors: authors)
  }

  static func makeAuthors(seed: UInt64) -> [SyntheticAuthor] {
    var generator = SeededGenerator(seed: seed).fork(0xA0)
    let names = [
      "alice", "Bob", "carol 🌸", "Dave the Relay Operator", "erin", "フランク", "Grace Hopper Fan Club Official",
      "heidi", "ivan", "Judy", "mallory", "Olivia Nostrich", "peggy", "Rupert", "sybil", "Trent", "victor",
      "Walter White Noise", "xavier", "Zoë",
    ]
    let alphabet = Array("023456789acdefghjklmnpqrstuvwxyz")
    return (0..<300).map { index in
      let head = String((0..<4).map { _ in alphabet[generator.int(in: 0...(alphabet.count - 1))] })
      let tail = String((0..<4).map { _ in alphabet[generator.int(in: 0...(alphabet.count - 1))] })
      return SyntheticAuthor(
        id: index, shortNpub: "npub1\(head)…\(tail)", displayName: generator.pick(names),
        hasNIP05: generator.chance(0.4))
    }
  }
}
