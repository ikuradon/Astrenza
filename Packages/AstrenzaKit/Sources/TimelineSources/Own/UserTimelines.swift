import Foundation
import HomeTimeline
import NostrKit
import SyncCore

/// A timeline the user defined (docs/spec.md, "Timelines"), as it is stored: an object whose `kind` says what it shows.
/// Whatever else it holds is kept as it is, so an older version of the app loses nothing of a newer one's.
public struct UserTimeline: Hashable, Sendable, Identifiable {
  /// What a timeline shows.
  public enum Sort: Hashable, Sendable {
    /// The posts of Home that fit.
    case home(HomeCondition)
    /// Posts of its own, which its own sync asks for.
    case own(TimelineSubject)
  }

  private var fields: [String: StoredValue]

  public init(_ sort: Sort, id: String = UUID().uuidString.lowercased()) {
    fields = ["id": .string(id)]
    switch sort {
    case .home(.media): fields["kind"] = .string("media")
    case .home(.links): fields["kind"] = .string("links")
    case .home(.reposts): fields["kind"] = .string("reposts")
    case .home(.words(let words)): (fields["kind"], fields["words"]) = (.string("words"), .string(words.text))
    case .own(.home(let person)): (fields["kind"], fields["person"]) = (.string("home"), .string(person.hex))
    case .own(.hashtag(let hashtag)): (fields["kind"], fields["hashtag"]) = (.string("hashtag"), .string(hashtag))
    }
  }

  /// `nil` for something without an id: nothing can name it.
  fileprivate init?(stored: StoredValue) {
    guard case .object(let fields) = stored, case .string = fields["id"] else { return nil }
    self.fields = fields
  }

  fileprivate var stored: StoredValue { .object(fields) }

  public var id: String { text("id") }

  /// The user's own name for it; empty: it goes by what it shows.
  public var name: String {
    get { text("name") }
    set { fields["name"] = newValue.isEmpty ? nil : .string(newValue) }
  }

  /// `nil` for a kind this version does not know.
  public var sort: Sort? {
    switch text("kind") {
    case "media": .home(.media)
    case "links": .home(.links)
    case "reposts": .home(.reposts)
    case "words": SearchWords(text("words")).map { .home(.words($0)) }
    case "home": PublicKey(hex: text("person")).map { .own(.home(of: $0)) }
    case "hashtag": text("hashtag").isEmpty ? nil : .own(.hashtag(text("hashtag")))
    default: nil
    }
  }

  /// What it shows of Home; `nil`: all of it, or posts of its own.
  public var condition: HomeCondition? { if case .home(let condition) = sort { condition } else { nil } }

  /// Whose posts it shows, when they are not Home's.
  public var subject: TimelineSubject? { if case .own(let subject) = sort { subject } else { nil } }

  /// The hashtag whose posts it shows, by anyone.
  public var hashtag: String? { if case .hashtag(let hashtag) = subject { hashtag } else { nil } }

  /// Where its reading position is kept (`StoredHomePosition`).
  public var place: String { "timeline-\(id)" }

  private func text(_ field: String) -> String {
    if case .string(let text) = fields[field] { return text }
    return ""
  }
}

/// The timelines of one account, in the user's order, and which one the Home tab shows. Kept on this device only.
public struct UserTimelines: Hashable, Sendable {
  /// With those of a kind this version does not know, which are kept and not shown.
  private var all: [UserTimeline] = []
  private var shownID: String?

  public init() {}

  /// The timelines the user sees.
  public var listed: [UserTimeline] { all.filter { $0.sort != nil } }

  /// The one the Home tab shows; `nil`: Home.
  public var shown: UserTimeline? { listed.first { $0.id == shownID } }

  public mutating func show(_ timeline: UserTimeline?) { shownID = timeline?.id }

  public mutating func add(_ timeline: UserTimeline) { all.append(timeline) }

  public mutating func rename(_ id: String, to name: String) {
    guard let index = all.firstIndex(where: { $0.id == id }) else { return }
    all[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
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
    all = all.map { $0.sort == nil ? $0 : next.next() ?? $0 }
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
