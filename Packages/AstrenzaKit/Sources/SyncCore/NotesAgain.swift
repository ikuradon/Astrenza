import NostrKit
import RelayCore

/// Notes no relay had whose author's relay list is not stored (decision 0002, "Resolvers", by-id reads). The list is
/// looked for on the index relays; when it comes, the notes are asked for once more, on the relays not asked yet. Their
/// cards do not wait for it. Pure; in memory.
public struct NotesAgain: Hashable, Sendable {
  public struct Note: Hashable, Sendable {
    public let hints: NoteHints
    /// Where it was asked for already.
    public let asked: Set<RelayURL>
  }

  public static let limit = 200

  private var notes: [PostName: Note] = [:]

  public init() {}

  /// Whoever comes past the limit is not waited for.
  public mutating func wait(for notes: [PostName: Note]) {
    for (id, note) in notes where self.notes.count < Self.limit { self.notes[id] = note }
  }

  /// These people were asked about, and of those `listed` the list is stored now. The notes to ask for again; the others
  /// of these people wait no longer.
  public mutating func asked(about people: Set<PublicKey>, listed: Set<PublicKey>) -> [PostName: Note] {
    let about = notes.filter { $0.value.hints.author.map(people.contains) ?? true }
    for id in about.keys { notes[id] = nil }
    return about.filter { $0.value.hints.author.map(listed.contains) ?? false }
  }
}
