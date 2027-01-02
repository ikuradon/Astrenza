import Foundation
import NostrKit
import ZapCore

/// The names the user gave people (docs/spec.md, "Profile"): an account's own, on this device alone. What shows a person
/// takes the one from here, and what is written or sent takes `HomeProfile.publicName`, so none of them leaves the device.
public struct Petnames: Hashable, Sendable {
  public static let none = Petnames()

  private var names: [PublicKey: String] = [:]
  /// Set while everybody is shown as a planet. It is the user's choice for the whole app and is not stored with the names.
  public var mask: PeopleMask?

  /// Characters of one, at most.
  static let longest = 100

  public init() {}

  /// As an account's store has them (`storedForm()`). Throws when it says something else: nothing may be saved over names
  /// that could not be read.
  public init(stored: Data) throws {
    let kept = try JSONDecoder().decode([String: String].self, from: stored)
    names = Dictionary(kept.compactMap { key, name in PublicKey(hex: key).map { ($0, name) } }) { first, _ in first }
  }

  public func storedForm() throws -> Data {
    try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: names.map { ($0.key.hex, $0.value) }))
  }

  public subscript(person: PublicKey) -> String? { names[person] }

  /// Everybody who has one.
  public var people: Set<PublicKey> { Set(names.keys) }

  /// Gives the person a name as it was typed, or takes it away when nothing is left of it on one line.
  public mutating func give(_ typed: String, to person: PublicKey) { names[person] = Self.line(typed) }

  /// What the account's follow list (kind 3) calls the person (NIP-02, a petname), on one line. Other apps write them
  /// there, some without being asked, and everybody can read them: it is offered and never shown by itself.
  public static func offered(for person: PublicKey, in list: Event?) -> String? {
    let tag = list?.tags.first { $0.name == "p" && $0.value.flatMap(PublicKey.init(hex:)) == person }
    return tag?[3].flatMap(line)
  }

  private static func line(_ name: String) -> String? { ShownText.line(name, limit: longest) }

  /// What is shown of somebody: the `stored` profile, with the name the user gave them, or masked. Also of somebody
  /// nothing is stored of (`HomeProfile.isStored`).
  public func profile(_ stored: HomeProfile?, of person: PublicKey) -> HomeProfile? {
    var profile = stored?.isStored == false ? nil : stored
    let (petname, mask) = (names[person], mask?.name(of: person))
    if profile == nil, petname != nil || mask != nil {
      profile = HomeProfile(name: nil, picture: nil)
      profile?.isStored = false
    }
    profile?.petname = petname
    profile?.mask = mask
    return profile
  }

  /// The name that stands for somebody whatever they call themselves: their planet's, or the one the user gave them.
  public func shownName(of person: PublicKey) -> String? { mask?.name(of: person) ?? names[person] }

  /// Those whose name is another one than in `others`.
  func changed(from others: Petnames) -> [PublicKey] {
    guard names != others.names else { return [] }
    return people.union(others.people).filter { names[$0] != others.names[$0] }.sorted()
  }
}

extension HomeProfile {
  /// The name that is shown.
  public var name: String? { mask ?? petname ?? publicName }

  /// What is drawn as `@handle` beside the name, when it says something else. After a petname it is what the person calls
  /// themselves, so that nobody passes for somebody else.
  public var handle: String? {
    guard !isMasked else { return nil }
    guard let petname else { return publicHandle }
    return [publicHandle, plainName].compactMap(\.self).first { $0.lowercased() != petname.lowercased() }
  }

  /// The custom emoji the shown name draws: a petname has none, nor has a planet.
  public var emoji: [String: String] { petname == nil && !isMasked ? publicEmoji : [:] }

  /// The public name without its custom emoji, which a handle does not draw.
  private var plainName: String? {
    guard let publicName, !publicEmoji.isEmpty else { return publicName }
    let words = HomeEmojiText.runs(publicName, emoji: publicEmoji).map { run in
      if case .text(let text) = run { text } else { " " }
    }
    let name = words.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return name.isEmpty ? nil : name
  }
}

extension HomeMaterializer {
  /// The names the user gave people from now on. Returns the posts that draw another one now, in the texts that name
  /// somebody too: the user asked for it. The list applies them as what came of a late profile, a change of a row's layout
  /// declared.
  /// A mask put on or taken off is everybody's other name.
  public mutating func name(_ petnames: Petnames) -> [EventID] {
    let people = petnames.changed(from: self.petnames)
    let isEverybody = petnames.mask != self.petnames.mask
    self.petnames = petnames
    var changed = Set<EventID>()
    if isEverybody {
      showProfiles(renamesTexts: true, &changed) { _ in true }
    } else {
      for person in people { showProfiles(renamesTexts: true, &changed) { $0 == person } }
    }
    return rows(of: changed.sorted { order(of: $0) < order(of: $1) })
  }
}
