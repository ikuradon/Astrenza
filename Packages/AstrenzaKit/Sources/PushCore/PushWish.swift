import AlertCore
import Foundation
import RelayCore

extension AlertKind {
  /// The protocol's word for it (NIP-WP, "Preferences").
  public var pushCategory: String { self == .message ? "dm" : rawValue }
}

/// What a push server is to tell an account of, and as it stored it: what both sides compare.
public struct PushWish: Hashable, Sendable {
  /// Always written out: a server that is not told turns on all it has.
  var categories: Set<String>
  /// Those that only come from people the account follows.
  var fromFollows: Set<String>
  var usesPublicMutes = true

  public var kinds: Set<AlertKind> { Set(AlertKind.allCases.filter { categories.contains($0.pushCategory) }) }

  /// What the server was asked for and stored, its defaults filled in. Unknown words are left out.
  init(_ preferences: PushJSON?) {
    let all = Set(preferences?["categories"]?.texts ?? [])
    categories = all
    switch preferences?["from"] {
    case .text(let source): fromFollows = source == Self.follows ? all : []
    case .object(let sources): fromFollows = all.filter { sources[$0]?.text == Self.follows }
    default: fromFollows = []
    }
    usesPublicMutes = preferences?["public_mute_list"] != false
  }

  /// `kinds`: those the server is to tell of.
  init(kinds: Set<AlertKind>, from source: AlertChoices.Source) {
    categories = Set(kinds.map(\.pushCategory))
    // Who wrote a message nobody but its reader can see, and whose posts are told of is a list of its own.
    fromFollows =
      source == .everyone ? [] : Set(kinds.filter { $0 != .message && $0 != .post }.map(\.pushCategory))
  }

  static let follows = "follows"

  var json: PushJSON {
    [
      "categories": .list(categories.sorted().map(PushJSON.text)),
      "from": .object(Dictionary(uniqueKeysWithValues: fromFollows.map { ($0, PushJSON.text(Self.follows)) })),
      "public_mute_list": .flag(usesPublicMutes),
    ]
  }
}

/// What one push server would do for one account, shown before anything is signed (docs/spec.md, "Notifications").
public struct PushOffer: Hashable, Sendable {
  /// Why it cannot be used.
  public enum Obstacle: Hashable, Sendable {
    /// It costs something, which this app cannot pay yet.
    case paid
    /// It does not send to the bridge of this build. Its operator can change that.
    case bridge
    /// It cannot keep to the people the account follows, as the user chose.
    case follows
    /// It has nothing of what the account is told of.
    case nothing
  }

  public let obstacle: Obstacle?
  /// The account's read relays it watches, in the order of its list, and the others.
  public let watched: [RelayURL]
  public let unwatched: [RelayURL]
  /// What the account wants to be told of and the server does not do: Astrenza looks these up itself, as for
  /// everything the relays it does not watch have.
  public let missing: Set<AlertKind>
  /// It could tell of messages too, which it may only do once the user agreed.
  public let offersMessages: Bool
  /// It may sign in to the account's relays as the account (a personal gateway).
  public let signsInAsUser: Bool
  /// The bridge learns the account's public key, as the server takes no blinded proof.
  public let tellsBridge: Bool
  let wish: PushWish

  /// `readRelays`: the account's, in the order of its list. `named`: the push server each of them names in its own
  /// page. `agreedToMessages`: the user said yes to what the server learns by them.
  public init(
    of server: PushServerDocument, by bridge: PushOrigin, for choices: AlertChoices, readRelays: [RelayURL],
    named: [RelayURL: PushOrigin], agreedToMessages: Bool = false
  ) {
    let attached = Set(readRelays.filter { named[$0] == server.origin && server.attachedRelays.contains($0) })
    let asked = server.watchesAnyRelay ? Set(readRelays.prefix(server.maximumReadRelays ?? .max)) : []
    watched = readRelays.filter { attached.contains($0) || asked.contains($0) }
    unwatched = readRelays.filter { !attached.contains($0) && !asked.contains($0) }

    let wanted = choices.isOn ? choices.kinds : []
    let offered = server.categories.union(server.optional)
    let has = wanted.filter { kind in
      // Whose new posts are told of is a list the server would have to be sent, which nothing does yet.
      kind != .post && offered.contains(kind.pushCategory) && (kind != .message || agreedToMessages)
    }
    offersMessages = offered.contains(AlertKind.message.pushCategory)
    missing = wanted.subtracting(has).union(choices.isOn && !choices.people.isEmpty ? [.post] : [])
    signsInAsUser = server.features.contains("user_auth")
    tellsBridge = server.wantsProof(from: bridge) && !server.takesBlindedProof
    wish = PushWish(kinds: has, from: choices.from)
    obstacle =
      if server.access == .paid {
        .paid
      } else if !server.takes(bridge) {
        .bridge
      } else if choices.from == .follows, !server.senders.contains(PushWish.follows) {
        .follows
      } else if has.isEmpty {
        .nothing
      } else {
        nil
      }
  }

  /// What it is going to tell of.
  public var kinds: Set<AlertKind> { wish.kinds }

  /// Whether `registration` was made for something else than the account is told of now: "Save" changes it.
  public func differs(from registration: PushRegistration) -> Bool { registration.stored.map { $0 != wish } ?? false }
}
