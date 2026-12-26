import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import SyncCore

/// The fields of a profile the app edits, as texts; an empty one is a field the profile does not have.
public struct ProfileFields: Hashable, Sendable {
  /// By the names the profile's JSON gives them.
  public enum Field: String, CaseIterable, Hashable, Sendable {
    case displayName = "display_name"
    case name
    case about
    case picture
    case banner
    case website
    case nip05
    /// Where zaps go (LUD-16).
    case lightning = "lud16"
  }

  /// Where they go without one (LUD-06): older apps wrote it, and it may be left behind in the profile.
  static let olderLightning = "lud06"

  /// What is wrong with a field's text.
  public enum Problem: Hashable, Sendable {
    /// A private key, or a piece of one.
    case containsPrivateKey
    /// More characters than the app writes into the field.
    case tooLong(limit: Int)
    /// Not an `https` address of a public host.
    case notHTTPS
    /// Not `name@example.com`.
    case notAnAddress
  }

  private var texts: [Field: String] = [:]

  /// The fields of a kind 0: none without one, or when its content cannot be read.
  public init(_ profile: Event? = nil) {
    guard let profile, let content = ProfileContent(profile.content) else { return }
    for field in Field.allCases { self[field] = content[field.rawValue] ?? "" }
    // As it is written: what the user does not change is not checked either.
    if self[.lightning].isEmpty { self[.lightning] = content[Self.olderLightning] ?? "" }
  }

  public subscript(field: Field) -> String {
    get { texts[field] ?? "" }
    set { texts[field] = newValue.isEmpty ? nil : newValue }
  }

  /// The fields that differ from what was shown, which are all a change writes.
  public func changed(from shown: ProfileFields) -> [Field] { Field.allCases.filter { self[$0] != shown[$0] } }

  /// What keeps a field from being written; an empty one is always fine.
  public func problem(with field: Field) -> Problem? {
    let text = written(field)
    guard !text.isEmpty else { return nil }
    if containsPrivateKey(field) { return .containsPrivateKey }
    // Not characters: one of those can hold any number of combining marks.
    if text.unicodeScalars.count > field.limit { return .tooLong(limit: field.limit) }
    switch field {
    case .displayName, .name, .about: return nil
    case .picture, .banner, .website: return Self.isPublicHTTPS(text) ? nil : .notHTTPS
    // A domain alone would be read as `_@domain`, which nobody means who is asked for a name.
    case .nip05: return text.contains("@") && NIP05Address(text) != nil ? nil : .notAnAddress
    // The same form, with a "+" in the name and never without one.
    case .lightning:
      return text.contains("@") && NIP05Address(text.replacing("+", with: "")) != nil ? nil : .notAnAddress
    }
  }

  func containsPrivateKey(_ field: Field) -> Bool {
    field.isAddress
      ? DraftTags.containsPrivateKeyPiece(inAddress: self[field]) : DraftTags.containsPrivateKeyPiece(self[field])
  }

  func written(_ field: Field) -> String { self[field].trimmingCharacters(in: .whitespacesAndNewlines) }

  private static func isPublicHTTPS(_ text: String) -> Bool {
    // A space would be escaped here, and stay a space in the profile.
    guard !text.contains(where: \.isWhitespace), let url = URL(string: text) else { return false }
    return PublicURL.loadable(url) != nil
  }
}

extension ProfileFields.Field {
  /// Not a text in the user's own words.
  public var isAddress: Bool {
    switch self {
    case .displayName, .name, .about: false
    case .picture, .banner, .website, .nip05, .lightning: true
    }
  }

  /// The most Unicode scalars the app writes; of a text about the account, as many as a profile shows.
  public var limit: Int {
    switch self {
    case .displayName, .name: 100
    case .about: 4_000
    case .picture, .banner, .website: 1_000
    case .nip05, .lightning: NIP05Address.maximumLength
    }
  }
}

extension EventDraft {
  /// The account's profile (kind 0) with the fields the user changed: nil when that changes nothing. `newest`: the
  /// newest one, which the new one replaces as a whole, so every other field and tag stays as it is, also one another
  /// app changed after `shown`, what the user began with. Nil for an account that has none yet.
  public static func profile(
    _ newest: Event?, edited: ProfileFields, from shown: ProfileFields, createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft? {
    guard let before = ProfileContent(newest?.content ?? "") else { throw .unreadableProfile }
    var content = before
    for field in edited.changed(from: shown) {
      guard !edited.containsPrivateKey(field) else { throw .containsPrivateKey }
      let text = edited.written(field)
      content.set(field.rawValue, text.isEmpty ? nil : text)
      // Zaps would go on to the address the user has just taken out or replaced.
      if field == .lightning { content.set(ProfileFields.olderLightning, nil) }
    }
    guard content != before else { return nil }
    return EventDraft(
      kind: AccountRecord.profile.rawValue, content: content.json, tags: newest?.tags ?? [],
      createdAt: time(createdAt, after: newest))
  }
}
