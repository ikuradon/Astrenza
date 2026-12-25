import Compose
import Observation

/// The editor of the account's profile: the fields as typed, what is wrong with them, and saving them.
@MainActor @Observable
final class ProfileEditorModel {
  /// Editing a field takes back what was said of it.
  var fields = ProfileFields() {
    didSet { for field in fields.changed(from: oldValue) { problems[field] = nil } }
  }
  /// What keeps a field from being saved. Only of fields the user changed: an address another app wrote stays as it is.
  private(set) var problems: [ProfileFields.Field: ProfileFields.Problem] = [:]
  /// Why the last save changed nothing. What was typed stays.
  private(set) var problem: WriteProblem?
  private(set) var isSaving = false
  private(set) var isSaved = false
  /// The stored profile was read: until then nothing can be typed that it would replace.
  private(set) var isOpen = false
  /// The profile the user began with.
  @ObservationIgnored private var shown = ProfileFields()
  @ObservationIgnored let writer: AccountWriter

  init(writer: AccountWriter) {
    self.writer = writer
  }

  /// Most apps show the display name before the name. One that has none gets none here.
  var hasDisplayName: Bool { isOpen && !shown[.displayName].isEmpty }
  var hasChanges: Bool { !fields.changed(from: shown).isEmpty }
  var canSave: Bool { hasChanges && !isSaving }

  func open() async {
    guard !isOpen else { return }
    shown = ProfileFields(await writer.stored(.profile))
    fields = shown
    isOpen = true
  }

  /// Checks a field once the user is done with it.
  func check(_ field: ProfileFields.Field) {
    guard fields[field] != shown[field] else { return }
    problems[field] = fields.problem(with: field)
  }

  /// Returns the first field that keeps the profile from being saved.
  @discardableResult
  func save() async -> ProfileFields.Field? {
    guard canSave else { return nil }
    problem = nil
    for field in fields.changed(from: shown) { check(field) }
    if let first = ProfileFields.Field.allCases.first(where: { problems[$0] != nil }) { return first }
    isSaving = true
    defer { isSaving = false }
    do {
      try await writer.saveProfile(fields, from: shown)
      isSaved = true
    } catch {
      problem = error
    }
    return nil
  }
}

extension ProfileFields.Problem {
  var message: String {
    switch self {
    case .containsPrivateKey: String(localized: "This holds a private key. It is not saved.")
    case .tooLong(let limit): String(localized: "At most \(limit) characters.")
    case .notHTTPS: String(localized: "Enter a whole address that starts with https://.")
    case .notAnAddress: String(localized: "Enter an address like name@example.com.")
    }
  }
}
