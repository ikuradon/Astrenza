import GRDB
import NostrKit

/// Errors of the GRDB store beyond the database's own.
public enum GRDBStoreError: Error, Hashable, Sendable {
  /// A filter asks for a tag that is not indexed: only single-letter tag names are (NIP-01).
  case tagNotIndexed(String)
  /// A stored row did not decode (its raw JSON, or a stored filter shape).
  case undecodable(String)
}

/// A NIP-01 filter as an SQL condition on the `event` table, matching what `Filter.matches(_:)` matches: every present
/// condition must hold, an empty list matches nothing, `since` and `until` are inclusive, a tag condition holds when
/// the first value of a tag with that name is one of the values (compared by bytes). `limit` is not part of it.
struct FilterSQL {
  private(set) var conditions: [String] = []
  private(set) var arguments = StatementArguments()

  init(_ filter: Filter) throws {
    // Hex ids and integer kinds travel as one JSON array each, so a long author list needs one argument, not one each.
    if let ids = filter.ids { add("event.id IN (SELECT value FROM json_each(?))", Self.json(ids.map(\.hex))) }
    if let authors = filter.authors {
      add("event.pubkey IN (SELECT value FROM json_each(?))", Self.json(authors.map(\.hex)))
    }
    if let kinds = filter.kinds {
      add("event.kind IN (SELECT value FROM json_each(?))", "[" + kinds.map(String.init).joined(separator: ",") + "]")
    }
    for name in filter.tagValues.keys.sorted() {
      guard Self.isIndexedTagName(name) else { throw GRDBStoreError.tagNotIndexed(name) }
      let values = filter.tagValues[name] ?? []
      guard !values.isEmpty else {
        conditions.append("0")
        continue
      }
      // Tag values are arbitrary text: bound one by one, never written into JSON or SQL.
      let marks = Array(repeating: "?", count: values.count).joined(separator: ",")
      conditions.append("event.seq IN (SELECT event_seq FROM event_tag WHERE name = ? AND value IN (\(marks)))")
      arguments += StatementArguments([name] + values)
    }
    if let since = filter.since { add("event.created_at >= ?", since) }
    if let until = filter.until { add("event.created_at <= ?", until) }
  }

  var whereClause: String { conditions.isEmpty ? "1" : conditions.joined(separator: " AND ") }

  private mutating func add(_ condition: String, _ argument: some DatabaseValueConvertible) {
    conditions.append(condition)
    arguments += [argument]
  }

  /// A JSON array of strings that need no escaping (lowercase hex).
  private static func json(_ hex: [String]) -> String {
    "[" + hex.map { "\"\($0)\"" }.joined(separator: ",") + "]"
  }

  /// Single-letter names, the tags NIP-01 filters can ask for and the only ones `event_tag` indexes.
  static func isIndexedTagName(_ name: String) -> Bool {
    guard name.utf8.count == 1, let byte = name.utf8.first else { return false }
    return (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
      || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
  }
}
