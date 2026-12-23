/// A profile's content (kind 0) as it is changed: one JSON object that other apps keep fields of their own in. The
/// order of the fields and every value that is not set stay as they were written, down to the digits of a number.
public struct ProfileContent: Hashable, Sendable {
  private struct Member: Hashable, Sendable {
    let key: String
    /// The value as written.
    var json: [UInt8]
    var text: String?
  }

  private var members: [Member] = []

  /// Nil when the content is not one JSON object: what is in it could not be kept. Blank content has no fields.
  public init?(_ content: String) {
    let bytes = Array(content.utf8)
    guard !content.allSatisfy(\.isWhitespace) else { return }
    guard let object = (try? JSONParser.parse(bytes))?.objectValue else { return nil }
    members = object.map { Member(key: $0.key, json: Array(bytes[$0.value.range]), text: $0.value.stringValue) }
  }

  /// The text a field holds; nil without the field, or when it holds something else.
  public subscript(key: String) -> String? { members.first { $0.key == key }?.text }

  /// Writes the field where it stands, or as the last one; nil takes it out.
  public mutating func set(_ key: String, _ text: String?) {
    let index = members.firstIndex { $0.key == key }
    guard let text else {
      if let index { members.remove(at: index) }
      return
    }
    var writer = JSONWriter()
    writer.string(text)
    let member = Member(key: key, json: writer.bytes, text: text)
    if let index { members[index] = member } else { members.append(member) }
  }

  public var json: String {
    var writer = JSONWriter()
    writer.raw("{")
    for (offset, member) in members.enumerated() {
      if offset > 0 { writer.raw(",") }
      writer.string(member.key)
      writer.raw(":")
      writer.raw(bytes: member.json)
    }
    writer.raw("}")
    return String(validating: writer.bytes, as: UTF8.self) ?? ""
  }
}
