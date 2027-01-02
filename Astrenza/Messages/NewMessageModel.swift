import Compose
import Foundation
import HomeTimeline
import NostrKit
import Observation
import StoreCore
import Sync

/// Finds the person a new message is for: by a name of somebody the account follows or has messages with, the one the
/// user gave them among them, or by an npub, an nprofile or a NIP-05 address.
@MainActor @Observable
final class NewMessageModel {
  struct Person: Identifiable, Hashable, Sendable {
    let key: PublicKey
    let profile: HomeProfile
    /// What the entry is looked for in.
    let words: String
    var id: PublicKey { key }
  }

  static let shownLimit = 50

  var text = "" {
    didSet {
      guard text != oldValue else { return }
      problem = nil
      // Never shown, looked up or kept.
      guard AccountEntry.beginsPrivateKey(text) else { return }
      text = ""
      problem = String(localized: "That was a private key. Never give yours to anybody.")
    }
  }
  private(set) var people: [Person] = []
  private(set) var problem: String?
  private(set) var isLookingUp = false
  @ObservationIgnored private let session: AccountSession
  /// People the account has messages with.
  @ObservationIgnored private let known: Set<PublicKey>

  init(messages: MessagesModel) {
    session = messages.session
    known = Set(messages.conversations.flatMap(\.conversation.people))
  }

  func open() async {
    let wanted = Array(session.ownActivity.follows.union(known))
    let petnames = session.writer.petnames.names
    let found = await session.writer.read { store in
      let stored = try store.events(matching: Filter(authors: wanted, kinds: [0])).compactMap { event in
        ProfileMetadata(event: event).map { (event.pubkey, HomeProfile($0)) }
      }
      let profiles = Dictionary(stored) { newest, _ in newest }
      return wanted.compactMap { person -> Person? in
        guard let profile = petnames.profile(profiles[person], of: person), profile.name != nil else { return nil }
        let words = [profile.petname, profile.publicName, profile.publicHandle, profile.nip05?.description]
        return Person(key: person, profile: profile, words: words.compactMap(\.self).joined(separator: "\n"))
      }
    }
    people = (found ?? []).sorted {
      ($0.profile.name ?? "").localizedStandardCompare($1.profile.name ?? "") == .orderedAscending
    }
  }

  private var entry: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var found: [Person] {
    let entry = entry
    let matching = entry.isEmpty ? people : people.filter { $0.words.localizedStandardContains(entry) }
    return Array(matching.prefix(Self.shownLimit))
  }

  /// The entry may be a whole key or address, which "Look up" finds out.
  var isAddress: Bool {
    let entry = entry.lowercased()
    return ["npub1", "nprofile1", "nostr:"].contains(where: entry.hasPrefix)
      || entry.contains("@") && !entry.contains(where: \.isWhitespace)
  }

  /// The person the entry names; nil: `problem` says why there is none.
  func lookUp() async -> PublicKey? {
    guard !isLookingUp, isAddress else { return nil }
    let asked = entry
    isLookingUp = true
    defer { isLookingUp = false }
    do {
      let key = try await session.writer.backend.resolve(asked)
      return asked == entry ? key : nil
    } catch {
      guard asked == entry else { return nil }
      problem = Self.message(error)
      return nil
    }
  }

  /// The sheet was closed: whoever is still asked for opens no conversation any more.
  func close() { text = "" }

  private static func message(_ failure: AccountEntry.Failure) -> String {
    if case .unrecognised = failure {
      return String(localized: "This is not an npub, an nprofile or an address such as name@example.com.")
    }
    return EntryProblem(failure).message
  }
}
