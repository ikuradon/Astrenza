import AlertCore
import Foundation
import NostrKit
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

  /// Of these, those a server may only tell of once the user agreed to what it learns by that.
  public var agreed: Set<AlertKind> { kinds.intersection([.message, .post]) }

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

  /// The kinds of the account's lists a server needs for it: the follows and the public mutes for its filters, the relay
  /// list for where to look, the profile for where zaps are paid to, and the relays for messages only with messages.
  /// Never what is muted privately.
  var listKinds: Set<Int> {
    var needed: Set<Int> = [RelayLists.contactListKind, Self.muteListKind, RelayLists.relayListKind]
    if kinds.contains(.zap) { needed.insert(0) }
    if kinds.contains(.message) { needed.insert(RelayLists.messageRelayKind) }
    return needed
  }

  /// All a server may be handed.
  public static let allListKinds = [
    0, RelayLists.contactListKind, muteListKind, RelayLists.relayListKind, RelayLists.messageRelayKind,
  ]
  private static let muteListKind = 10_000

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
    /// The account is not to be told of anything.
    case off
    /// It has nothing of what the account is told of.
    case nothing
    /// It cannot keep to the people the account follows, as the user chose.
    case follows
  }

  public let obstacle: Obstacle?
  /// The account's read relays it watches, in the order of its list, and the others.
  public let watched: [RelayURL]
  public let unwatched: [RelayURL]
  /// What the account wants to be told of and the server does not do: Astrenza looks these up itself, as for
  /// everything the relays it does not watch have.
  public let missing: Set<AlertKind>
  /// It could tell of messages too, and of new posts of chosen people, each of which it may only do once the user agreed
  /// to what it learns by that.
  public let offersMessages: Bool
  public let offersPosts: Bool
  /// It takes only so many of the people the account chose, those chosen first: the app looks for posts of the others.
  /// Nil: all of them.
  public let peopleTaken: Int?
  /// Whether it watches a relay messages of the account come to.
  public let seesMessages: Bool
  /// It may sign in to the account's relays as the account (a personal gateway).
  public let signsInAsUser: Bool
  /// The bridge learns the account's public key, as the server takes no blinded proof.
  public let tellsBridge: Bool
  let wish: PushWish

  /// `readRelays`: the account's, in the order of its list. `messageRelays`: those its messages come to. `named`: the
  /// push server each of them names in its own page. `agreed`: of messages and posts, what the user said yes to.
  public init(
    of server: PushServerDocument, by bridge: PushOrigin, for choices: AlertChoices, readRelays: [RelayURL],
    messageRelays: [RelayURL] = [], named: [RelayURL: PushOrigin], agreed: Set<AlertKind> = []
  ) {
    func isAttached(_ relay: RelayURL) -> Bool {
      named[relay] == server.origin && server.attachedRelays.contains(relay)
    }
    let attached = Set(readRelays.filter(isAttached))
    let asked = server.watchesAnyRelay ? Set(readRelays.prefix(server.maximumReadRelays ?? .max)) : []
    watched = readRelays.filter { attached.contains($0) || asked.contains($0) }
    unwatched = readRelays.filter { !attached.contains($0) && !asked.contains($0) }

    let wanted = choices.isOn ? choices.kinds : []
    let offered = server.categories.union(server.optional)
    var has = wanted.filter { kind in
      kind != .post && offered.contains(kind.pushCategory) && (kind != .message || agreed.contains(.message))
    }
    offersMessages = offered.contains(AlertKind.message.pushCategory)
    // Only where it has to be asked for by name does a server know the way to say whose.
    offersPosts = server.optional.contains(AlertKind.post.pushCategory) && server.maximumPeople > 0
    peopleTaken = choices.people.count > server.maximumPeople ? server.maximumPeople : nil
    // Also while nobody is chosen: whoever is chosen later needs no signature.
    if choices.isOn, offersPosts, agreed.contains(.post) { has.insert(.post) }
    seesMessages = server.watchesAnyRelay || messageRelays.contains(where: isAttached)
    missing = wanted.union(choices.isOn && !choices.people.isEmpty ? [.post] : []).subtracting(has)
    signsInAsUser = server.features.contains("user_auth")
    tellsBridge = server.tells(bridge)
    wish = PushWish(kinds: has, from: choices.from)
    obstacle =
      if server.access == .paid {
        .paid
      } else if !server.takes(bridge) {
        .bridge
      } else if !choices.isOn {
        .off
      } else if has.isEmpty {
        .nothing
      } else if !wish.fromFollows.isEmpty, !server.senders.contains(PushWish.follows) {
        .follows
      } else {
        nil
      }
  }

  /// It is of use once the user says yes to messages or to new posts, and not before: it has nothing else of what the
  /// account is told of.
  public var needsYes: Bool { obstacle == .nothing && (offersMessages || offersPosts) }

  /// What it is going to tell of.
  public var kinds: Set<AlertKind> { wish.kinds }

  /// A server that is on can be told what was chosen since: also that it has nothing of it, and then it sends nothing.
  public var takesChange: Bool { obstacle == nil || obstacle == .nothing }

  /// Of the account's last notifications, each with the relays it was seen on, how many this server could have told of.
  /// Nil: too few to say anything by, or it has nothing but messages and new posts, which are not among them.
  public func share(of last: [Set<RelayURL>]) -> Share? {
    guard last.count >= 20, !kinds.isSubset(of: [.message, .post]) else { return nil }
    return Share(seen: last.count { !$0.isDisjoint(with: watched) }, all: last.count)
  }

  public struct Share: Hashable, Sendable {
    public let seen: Int
    public let all: Int
  }

  /// Whether `registration` was made for something else than the account is told of now: "Save" changes it. So it does
  /// where the server says that it has what nobody signed for.
  public func differs(from registration: PushRegistration) -> Bool {
    registration.stored.map { $0 != wish || registration.agreed != wish.agreed } ?? false
  }
}
