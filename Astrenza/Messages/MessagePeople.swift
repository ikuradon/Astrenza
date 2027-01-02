import Compose
import DirectMessages
import HomeTimeline
import NostrKit
import Observation
import Resolvers
import StoreCore
import TimelineSources

/// The names and pictures of the people messages are with: what is stored of their profiles, and one lookup for those
/// nothing is stored of. Only for people a screen shows: anybody can write, and each would be a lookup.
@MainActor @Observable
final class MessagePeople {
  /// Far more than a screen shows, and about half of what the app's cache holds: somebody can follow thousands.
  private static let mostPictures = 100

  /// As they are published: what shows is `profile(of:)`.
  private var profiles: [PublicKey: HomeProfile] = [:]
  let pictures: AccountPictures
  @ObservationIgnored private let session: AccountSession
  @ObservationIgnored private var asked: Set<PublicKey> = []
  /// Those whose picture is loaded too.
  @ObservationIgnored private var pictured: Set<PublicKey> = []
  @ObservationIgnored private var waiting: [PublicKey] = []
  /// Those nothing was found of.
  @ObservationIgnored private var nameless: Set<PublicKey> = []
  @ObservationIgnored private var loading: Task<Void, Never>?
  /// What asks for the profiles this device lacks, once it can.
  @ObservationIgnored private var sync: (any AccountSync)?

  /// `images`: where the pictures come from; nil: the app's cache.
  init(session: AccountSession, images: ImageCache? = nil) {
    self.session = session
    pictures = AccountPictures(atMost: Self.mostPictures, from: images)
  }

  /// What is known of them, with the name the user gave them.
  func profile(of person: PublicKey) -> HomeProfile? {
    session.writer.petnames.names.profile(profiles[person], of: person)
  }

  /// A person's name on one line, else their short key.
  func name(of person: PublicKey) -> String { Self.name(profile(of: person), of: person) }

  /// The same where people are only listed: masked as in the timelines, which those a message is with never are.
  func shownProfile(of person: PublicKey) -> HomeProfile? {
    session.writer.petnames.shown.profile(profiles[person], of: person)
  }

  func shownName(of person: PublicKey) -> String { Self.name(shownProfile(of: person), of: person) }

  private static func name(_ profile: HomeProfile?, of person: PublicKey) -> String {
    profile?.name.map(NotSentSection.line) ?? HomeKeyLabel.short(person)
  }

  /// The name a group has, else everybody in it, or the first two of a larger group and how many more. Anybody in it can
  /// name it: one line that cannot turn the text around, and a name nobody can see is none.
  func title(of conversation: Conversation, named subject: String?) -> String {
    if let subject, subject.unicodeScalars.contains(where: Self.isSeen) { return NotSentSection.line(subject) }
    let people = conversation.people
    guard !people.isEmpty else { return String(localized: "Notes to yourself") }
    guard people.count > 3 else { return people.map(name).formatted(.list(type: .and)) }
    return String(localized: "\(name(of: people[0])), \(name(of: people[1])) and \(people.count - 2) others")
  }

  private static func isSeen(_ scalar: Unicode.Scalar) -> Bool {
    !scalar.properties.isWhitespace && !scalar.properties.isDefaultIgnorableCodePoint
  }

  /// A screen shows these people. The rows of a list ask one after another: one lookup for all. `onlyNames`: they are
  /// named in a text, which anybody can write, so no picture of theirs is loaded: its server would learn of the reader.
  func show(_ people: [PublicKey], onlyNames: Bool = false) {
    if !onlyNames {
      pictured.formUnion(people)
      loadPictures(of: people)
    }
    let new = people.filter { asked.insert($0).inserted }
    guard !new.isEmpty else { return }
    waiting += new
    guard loading == nil else { return }
    loading = Task {
      while !waiting.isEmpty {
        try? await Task.sleep(for: .milliseconds(50))
        let next = waiting
        waiting = []
        await load(next)
      }
      loading = nil
    }
  }

  private func load(_ people: [PublicKey]) async {
    await read(people)
    let missing = people.filter { profiles[$0] == nil }
    guard !missing.isEmpty else { return }
    // Asked again when a screen shows them the next time, or once there are relays to ask.
    asked.subtract(missing)
    nameless.formUnion(missing)
    guard let sync else { return }
    let result = await sync.lookUpProfiles(missing, for: .screen)
    await read(Array(result.found))
    ResolverDisplay.shared.lookedUp(result)
  }

  /// The relays can be asked: also for those shown before.
  func look(with sync: any AccountSync) {
    self.sync = sync
    let missing = Array(nameless)
    nameless = []
    // By name: whose picture is wanted too is in `pictured` already, and the others may only be named in a text.
    show(missing, onlyNames: true)
  }

  private func read(_ people: [PublicKey]) async {
    guard !people.isEmpty else { return }
    let stored = await session.writer.read { store in
      Dictionary(
        try store.events(matching: Filter(authors: people, kinds: [0])).compactMap { event in
          ProfileMetadata(event: event).map { (event.pubkey, HomeProfile($0)) }
        }
      ) { newest, _ in newest }
    }
    for (person, profile) in stored ?? [:] where profiles[person] != profile { profiles[person] = profile }
    loadPictures(of: people.filter(pictured.contains))
  }

  /// Of these alone: each row asks for its own each time it comes up.
  private func loadPictures(of people: [PublicKey]) {
    pictures.load(
      people.compactMap { profiles[$0]?.picture }, by: session.mediaServer.route,
      mayDownload: !session.state.picturesWait)
  }

  /// A profile of somebody shown changed, or came at last.
  func received(_ batch: [Event]) async {
    await read(
      batch.filter { $0.kind == 0 && (asked.contains($0.pubkey) || nameless.contains($0.pubkey)) }.map(\.pubkey))
  }
}
