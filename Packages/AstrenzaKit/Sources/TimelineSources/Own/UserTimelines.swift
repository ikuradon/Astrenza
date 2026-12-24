import Foundation
import HomeTimeline
import NostrKit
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
    switch contents.subject {
    case nil: fields["of"] = .string("home")
    case .home(let person)?: (fields["of"], fields["person"]) = (.string("person"), .string(person.hex))
    case .hashtag(let hashtag)?: (fields["of"], fields["hashtag"]) = (.string("hashtag"), .string(hashtag))
    }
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
    case "hashtag": return text("hashtag").flatMap { $0.isEmpty ? nil : .own(.hashtag($0), condition) }
    default: return nil
    }
  }

  /// What its posts must be like; `nil`: all of them show.
  public var condition: HomeCondition? {
    contents.flatMap { $0.condition.isEmpty ? nil : $0.condition }
  }

  /// Whose posts it shows, when they are not Home's.
  public var subject: TimelineSubject? { contents?.subject }

  /// The hashtag whose posts it shows, by anyone.
  public var hashtag: String? { if case .hashtag(let hashtag) = subject { hashtag } else { nil } }

  /// Where its reading position is kept (`StoredHomePosition`).
  public var place: String { "timeline-\(id)" }

  // MARK: Stored form

  private static let kind = "posts"
  private static let known: Set<String> = [
    "id", "name", "kind", "of", "person", "hashtag", "shows", "words", "without", "languages",
  ]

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

  /// Its source stays, and its place with it. One that would show all of Home stays as it is.
  public mutating func change(_ id: String, to condition: HomeCondition) {
    guard let index = all.firstIndex(where: { $0.id == id }), let old = all[index].contents,
      old.subject != nil || !condition.isEmpty
    else { return }
    all[index].write(condition)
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
