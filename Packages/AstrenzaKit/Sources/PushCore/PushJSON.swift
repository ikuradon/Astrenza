import Foundation

/// What a server wrote, read field by field: one of another type than expected is as good as missing, and one nobody
/// knows is not looked at.
enum PushJSON: Hashable, Sendable {
  case null
  case flag(Bool)
  case number(Int64)
  /// With a fraction, or too large: nothing here counts in those.
  case otherNumber(Double)
  case text(String)
  case list([PushJSON])
  case object([String: PushJSON])

  /// Nil when it is no JSON, or nested deeper than anything that is read here.
  init?(_ data: Data) {
    guard let read = try? JSONDecoder().decode(PushJSON.self, from: data) else { return nil }
    self = read
  }

  subscript(key: String) -> PushJSON? {
    if case .object(let members) = self { members[key] } else { nil }
  }

  var text: String? { if case .text(let text) = self { text } else { nil } }
  var number: Int64? { if case .number(let number) = self { number } else { nil } }
  /// One that is counted with: no time or number of an honest server is so large that this fails.
  var counted: Int64? { number.map { min(max($0, 0), 1 << 40) } }
  var isTrue: Bool { self == .flag(true) }

  /// A stranger's list, cut where no honest one ends.
  var list: ArraySlice<PushJSON>? { if case .list(let list) = self { list.prefix(1_000) } else { nil } }
  var texts: [String] { (list ?? []).compactMap(\.text) }

  /// The same bytes for the same content: what is signed is the hash of them.
  var data: Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(self) else { preconditionFailure("these values always encode") }
    return data
  }
}

extension PushJSON: Codable {
  /// Each level takes its share of the stack, and a thread in the background has little: some hundred levels of brackets
  /// would end the app. Nothing that is read here has ten.
  private static let maximumDepth = 32

  init(from decoder: any Decoder) throws {
    guard decoder.codingPath.count <= Self.maximumDepth else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(codingPath: [], debugDescription: "nested too deep"))
    }
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let flag = try? value.decode(Bool.self) {
      self = .flag(flag)
    } else if let number = try? value.decode(Int64.self) {
      self = .number(number)
    } else if let number = try? value.decode(Double.self) {
      self = .otherNumber(number)
    } else if let text = try? value.decode(String.self) {
      self = .text(text)
    } else if let list = try? value.decode([PushJSON].self) {
      self = .list(list)
    } else {
      self = .object(try value.decode([String: PushJSON].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .null: try value.encodeNil()
    case .flag(let flag): try value.encode(flag)
    case .number(let number): try value.encode(number)
    case .otherNumber(let number): try value.encode(number)
    case .text(let text): try value.encode(text)
    case .list(let list): try value.encode(list)
    case .object(let members): try value.encode(members)
    }
  }
}

extension PushJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral,
  ExpressibleByDictionaryLiteral
{
  init(stringLiteral text: String) { self = .text(text) }
  init(booleanLiteral flag: Bool) { self = .flag(flag) }
  init(arrayLiteral values: PushJSON...) { self = .list(values) }
  init(dictionaryLiteral members: (String, PushJSON)...) { self = .object(Dictionary(members) { $1 }) }
}
