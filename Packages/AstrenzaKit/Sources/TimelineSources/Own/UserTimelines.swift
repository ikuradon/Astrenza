import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import SyncCore

/// A timeline the user defined (docs/spec.md, "Timelines"), as it is stored: an object that says whose posts it shows and
/// what they must be like. Whatever else it holds is kept as it is, so an older version of the app loses nothing of a
/// newer one's.
public struct UserTimeline: Hashable, Sendable, Identifiable {
  /// What a timeline shows: the posts of its source for which its condition holds.
  public struct Contents: Hashable, Sendable {
    /// Whose posts, which its own sync asks for; `nil`: Home's.
    public var subject: TimelineSubject?
    public var condition: HomeCondition

    /// Home with fewer rows.
    public static func home(_ condition: HomeCondition) -> Self { Self(subject: nil, condition: condition) }

    /// Posts of its own.
    public static func own(_ subject: TimelineSubject, _ condition: HomeCondition = HomeCondition()) -> Self {
      Self(subject: subject, condition: condition)
    }
  }

  private var fields: [String: StoredValue]

  public init(_ contents: Contents, id: String = UUID().uuidString.lowercased()) {
    fields = ["id": .string(id), "kind": .string(Self.kind)]
    write(contents.subject)
    write(contents.condition)
  }

  /// `nil` for something without an id: nothing can name it.
  fileprivate init?(stored: StoredValue) {
    guard case .object(let fields) = stored, case .string = fields["id"] else { return nil }
    self.fields = Self.migrated(fields)
  }

  fileprivate var stored: StoredValue { .object(fields) }

  public var id: String { text("id") ?? "" }

  /// The user's own name for it; empty: it goes by what it shows.
  public var name: String {
    get { text("name") ?? "" }
    set { fields["name"] = newValue.isEmpty ? nil : .string(newValue) }
  }

  /// `nil` for one this version does not know, or without what makes it more than Home itself. A field it does not know
  /// may be a condition: without it the timeline would show what it is meant to leave out.
  public var contents: Contents? {
    guard text("kind") == Self.kind, Self.known.isSuperset(of: fields.keys), let condition = storedCondition else {
      return nil
    }
    switch text("of") {
    case "home": return condition.isEmpty ? nil : .home(condition)
    case "person": return PublicKey(hex: text("person") ?? "").map { .own(.home(of: $0), condition) }
    default: return storedSubject.map { .own($0, condition) }
    }
  }

  /// What its posts must be like; `nil`: all of them show.
  public var condition: HomeCondition? {
    contents.flatMap { $0.condition.isEmpty ? nil : $0.condition }
  }

  /// Whose posts it shows, when they are not Home's.
  public var subject: TimelineSubject? { contents?.subject }

  /// The hashtags one of which all its posts have.
  public var hashtags: [String] { subject?.asked?.tagValues["t"] ?? [] }

  /// Its posts may be anybody's.
  public var isOfAnybody: Bool { subject?.asked.map { $0.authors == nil } ?? false }

  /// Where its reading position is kept (`StoredHomePosition`).
  public var place: String { "timeline-\(id)" }

  // MARK: Stored form

  private static let kind = "posts"
  private static let known: Set<String> = [
    "id", "name", "kind", "of", "person", "hashtag", "hashtags", "list", "relays", "filter", "shows", "words",
    "without", "languages",
  ]

  /// One hashtag is stored as the versions before several of them did, and a source with a field they do not know is not
  /// shown by them, but kept.
  fileprivate mutating func write(_ subject: TimelineSubject?) {
    for field in ["person", "hashtag", "hashtags", "list", "relays", "filter"] { fields[field] = nil }
    switch subject {
    case nil: fields["of"] = .string("home")
    case .home(let person)?: (fields["of"], fields["person"]) = (.string("person"), .string(person.hex))
    case .hashtags(let hashtags)?:
      fields["of"] = .string("hashtag")
      if hashtags.count == 1 {
        fields["hashtag"] = .string(hashtags[0])
      } else {
        fields["hashtags"] = .array(hashtags.map(StoredValue.string))
      }
    case .list(let address, let hints)?:
      (fields["of"], fields["list"]) = (.string("list"), .string(address.description))
      fields["relays"] = Self.stored(hints)
    case .filter(let filter)?:
      (fields["of"], fields["relays"]) = (.string("filter"), Self.stored(filter.relays))
      fields["filter"] = (try? filter.posts.jsonBytes()).flatMap {
        try? JSONDecoder().decode(StoredValue.self, from: Data($0))
      }
    }
  }

  private static func stored(_ relays: [RelayURL]) -> StoredValue? {
    relays.isEmpty ? nil : .array(relays.map { .string($0.string) })
  }

  /// Whose posts it shows, when that is neither Home nor somebody's; `nil` for what this version does not know.
  private var storedSubject: TimelineSubject? {
    switch text("of") {
    case "hashtag":
      let hashtags = fields["hashtags"] == nil ? text("hashtag").map { [$0] } : texts("hashtags")
      guard let hashtags, !hashtags.isEmpty, !hashtags.contains(where: \.isEmpty) else { return nil }
      return .hashtags(hashtags)
    case "list":
      guard let address = text("list").flatMap(EventCoordinate.init), PeopleList.isList(address) else { return nil }
      return .list(address, hints: (texts("relays") ?? []).compactMap(RelayURL.init(normalizing:)))
    case "filter":
      guard let stored = fields["filter"], let json = try? JSONEncoder().encode(stored),
        let text = String(bytes: json, encoding: .utf8), let posts = try? PostFilter.read(text).filter
      else { return nil }
      let relays = fields["relays"] == nil ? [] : texts("relays")
      guard let relays, case let known = relays.compactMap(RelayURL.init(normalizing:)), known.count == relays.count
      else { return nil }
      return PostFilter(relays: known, posts: posts).map(TimelineSubject.filter)
    default: return nil
    }
  }

  private func texts(_ field: String) -> [String]? {
    guard case .array(let values) = fields[field] else { return nil }
    let texts = values.compactMap { if case .string(let text) = $0 { text } else { nil } }
    return texts.count == values.count ? texts : nil
  }

  fileprivate mutating func write(_ condition: HomeCondition) {
    fields["shows"] = condition.sort == .everything ? nil : .string(condition.sort.rawValue)
    fields["words"] = condition.words.map { .string($0.text) }
    fields["without"] = condition.without.map { .string($0.text) }
    let languages = condition.languages.sorted().map(StoredValue.string)
    fields["languages"] = languages.isEmpty ? nil : .array(languages)
  }

  /// `nil` when a part of it cannot be read: the timeline would show what it is meant to leave out.
  private var storedCondition: HomeCondition? {
    var condition = HomeCondition()
    if fields["shows"] != nil {
      guard let sort = text("shows").flatMap(HomeCondition.Sort.init) else { return nil }
      condition.sort = sort
    }
    if fields["words"] != nil {
      guard let words = storedWords("words") else { return nil }
      condition.words = words
    }
    if fields["without"] != nil {
      guard let without = storedWords("without") else { return nil }
      condition.without = without
    }
    if let stored = fields["languages"] {
      guard case .array(let languages) = stored else { return nil }
      for language in languages {
        guard case .string(let code) = language, !code.isEmpty else { return nil }
        condition.languages.insert(code)
      }
    }
    return condition
  }

  /// A timeline was once one sort or one source, which its `kind` named. It becomes one with a condition as it is read,
  /// and is stored so with the next change: its id, by which its place is kept, and its name stay.
  private static func migrated(_ old: [String: StoredValue]) -> [String: StoredValue] {
    guard case .string(let kind) = old["kind"] else { return old }
    var fields = old
    switch kind {
    case "media", "links", "reposts": (fields["of"], fields["shows"]) = (.string("home"), .string(kind))
    case "words": fields["of"] = .string("home")
    case "home": fields["of"] = .string("person")
    case "hashtag": fields["of"] = .string("hashtag")
    default: return old
    }
    fields["kind"] = .string(Self.kind)
    return fields
  }

  /// None when some of them would not count.
  private func storedWords(_ field: String) -> SearchWords? {
    text(field).flatMap { SearchWords.isTooLong($0) ? nil : SearchWords($0) }
  }

  private func text(_ field: String) -> String? {
    if case .string(let text) = fields[field] { text } else { nil }
  }
}

/// The timelines of one account, in the user's order, and which one the Home tab shows. Kept on this device only.
public struct UserTimelines: Hashable, Sendable {
  /// With those this version does not know, which are kept and not shown.
  private var all: [UserTimeline] = []
  private var shownID: String?

  public init() {}

  /// The timelines the user sees.
  public var listed: [UserTimeline] { all.filter { $0.contents != nil } }

  /// The one the Home tab shows; `nil`: Home.
  public var shown: UserTimeline? { listed.first { $0.id == shownID } }

  public mutating func show(_ timeline: UserTimeline?) { shownID = timeline?.id }

  public mutating func add(_ timeline: UserTimeline) { all.append(timeline) }

  public mutating func rename(_ id: String, to name: String) {
    guard let index = all.firstIndex(where: { $0.id == id }) else { return }
    all[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Its place stays. So does whose Home or which list it shows: that would be another timeline. The hashtags, relays and
  /// filter it is made of may change. One that would show all of Home stays as it is.
  public mutating func change(_ id: String, to contents: UserTimeline.Contents) {
    guard let index = all.firstIndex(where: { $0.id == id }), let old = all[index].contents,
      old.subject != nil || !contents.condition.isEmpty
    else { return }
    if let subject = contents.subject, subject != old.subject {
      switch (old.subject, subject) {
      case (.hashtags, .hashtags), (.filter, .filter): all[index].write(subject)
      default: return
      }
    }
    all[index].write(contents.condition)
  }

  public mutating func remove(_ id: String) {
    all.removeAll { $0.id == id }
    if shownID == id { shownID = nil }
  }

  /// Puts the listed ones in the order of `ids`; each of the others keeps its place in the list.
  public mutating func order(_ ids: [String]) {
    let listed = listed
    guard ids.count == listed.count, Set(ids) == Set(listed.map(\.id)) else { return }
    var next = ids.compactMap { id in listed.first { $0.id == id } }.makeIterator()
    all = all.map { $0.contents == nil ? $0 : next.next() ?? $0 }
  }

  // MARK: Stored form

  private static let (list, shown) = ("timelines", "shown")

  public init(stored: Data) throws {
    let fields = try JSONDecoder().decode([String: StoredValue].self, from: stored)
    if case .string(let id) = fields[Self.shown] { shownID = id }
    guard case .array(let timelines) = fields[Self.list] else { return }
    all = timelines.compactMap(UserTimeline.init(stored:))
  }

  public func storedForm() throws -> Data {
    var fields = [Self.list: StoredValue.array(all.map(\.stored))]
    fields[Self.shown] = shownID.map(StoredValue.string)
    return try JSONEncoder().encode(fields)
  }
}

/// Any JSON, kept as it was read.
private enum StoredValue: Hashable, Sendable, Codable {
  case null
  case bool(Bool)
  case integer(Int64)
  case number(Double)
  case string(String)
  case array([StoredValue])
  case object([String: StoredValue])

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .integer(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([StoredValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: StoredValue].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .integer(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}
