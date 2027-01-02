import AlertCore
import Foundation
import NostrKit

/// A push as it is shown (docs/spec.md, "Push servers"), made without asking anybody. Every push gets one: iOS shows
/// something in any case, and what nothing is known of says only that something came.
public struct PushCard: Hashable, Sendable {
  public enum Words: Hashable, Sendable {
    case something
    case news(AlertNotice)
    /// From somebody the account muted, where the server does not know that.
    case muted
    /// From somebody who may be muted: there was no room to say whom the account muted.
    case unsure
    /// The number of those held back, as too many came at once.
    case more(Int)
    case test
    /// The server waits for its code, which the app sends back.
    case activation
    /// This server stops before long, unless the app is opened.
    case ending(server: String)
  }

  public internal(set) var words: Words
  /// Nil: it belongs to no account of this phone.
  public internal(set) var link: AlertLink?
  /// Whose it is, while several accounts are told of.
  public internal(set) var owner: String?
  public internal(set) var hasSound = false
  /// What to note as shown.
  public internal(set) var shown: AlertLog.Entry?
  /// For the app alone.
  public internal(set) var code: PushCode?

  public init(_ words: Words = .something, link: AlertLink? = nil, owner: String? = nil, hasSound: Bool = false) {
    (self.words, self.link, self.owner, self.hasSound) = (words, link, owner, hasSound)
  }

  public var isPassive: Bool {
    switch words {
    case .news(let notice): notice.isPassive
    case .muted, .unsure: true
    case .something, .more, .test, .activation, .ending: false
    }
  }

  /// The notification of the same thing that is there already goes, and this one comes without a sound.
  public mutating func takePlaces(among shown: [AlertLink?]) -> [Int] {
    guard let link else { return [] }
    if link.event != nil, shown.contains(where: { $0?.event == link.event && $0?.account == link.account }) {
      hasSound = false
    }
    return shown.indices.filter { shown[$0].map(link.takesPlace) == true }
  }
}

/// What a server wants to hear back before it sends anything else.
public struct PushCode: Hashable, Sendable, Codable {
  public let server: String
  public let registration: String
  public let code: String
  public let cameAt: Int64
}

extension PushCode: CustomStringConvertible, CustomReflectable {
  public var description: String { "PushCode(hidden)" }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// What the extension leaves for the app, and for itself the next time.
public struct PushLog: Hashable, Sendable, Codable {
  public private(set) var shown = AlertLog()
  private(set) var codes: [PushCode] = []

  public init() {}

  /// Those a server may still wait for.
  public func codes(at now: Int64) -> [PushCode] { codes.filter { $0.cameAt > now - Self.codeAge } }

  static let (codeAge, codeLimit): (Int64, Int) = (86_400, 20)

  public mutating func note(_ card: PushCard, at now: Int64) {
    if let entry = card.shown { shown.note(entry) }
    codes.removeAll { $0.cameAt < now - Self.codeAge || $0.registration == card.code?.registration }
    if let code = card.code { codes = codes.suffix(Self.codeLimit - 1) + [code] }
  }
}

/// What a push is read with.
public struct PushReader: Sendable {
  let records: [PushRecord]
  let names: PushNames
  let told: AppAlertLog
  let shown: AlertLog
  let now: Int64

  public init(records: [PushRecord], names: PushNames, told: AppAlertLog, shown: AlertLog, now: Int64) {
    (self.records, self.names, self.told, self.shown, self.now) = (records, names, told, shown, now)
  }

  /// `body`: as the bridge hands it on, in Base64 (`wp`).
  public func card(for body: String?) -> PushCard {
    // Whose keys open it says which server sent it, and nothing inside can say otherwise.
    guard let body, body.utf8.count <= 2 * PushKeys.longestBody, let sealed = Data(base64Encoded: body),
      let (record, plain) = records.firstNonNil({ record in record.keys.open(sealed).map { (record, $0) } }),
      let message = PushMessage(plain)
    else { return PushCard() }
    var card = PushCard()
    if case .activation(let code) = message.content {
      // It may be here before the server's answer that names the registration.
      card.code = PushCode(
        server: record.server.name, registration: message.registration, code: code, cameAt: now)
    }
    // Without a registration of this account under that name nothing of it is shown.
    guard record.registrations[message.account]?.id == message.registration else { return card }
    fill(&card, with: message, from: record)
    return card
  }

  private func fill(_ card: inout PushCard, with message: PushMessage, from record: PushRecord) {
    var link = AlertLink(account: message.account)
    (link.server, link.registration) = (record.server.name, message.registration)
    // Looking at Mentions takes away whatever says no time of its own.
    link.date = 0
    card.owner = names.accounts[message.account]?.owner
    switch message.content {
    case .activation: (card.words, card.hasSound) = (.activation, true)
    case .expiring: card.words = .ending(server: record.name ?? record.server.name)
    case .test: (card.words, card.hasSound) = (.test, true)
    case .unknown: break
    // Those before them made their sounds. Without a number it is a single thing the server had no room for.
    case .wake(let count): (card.words, card.hasSound) = (count.map(PushCard.Words.more) ?? .something, count == nil)
    case .event(let event): tell(of: event, to: message.account, in: &card, &link)
    }
    card.link = link
  }

  private func tell(
    of event: PushMessage.Event, to account: PublicKey, in card: inout PushCard, _ link: inout AlertLink
  ) {
    let date = event.date.map { min($0, now) }
    card.shown = AlertLog.Entry(account: account, event: event.id, date: date, shownAt: now)
    let known = names.accounts[account]
    var alert = Alert(
      account: account, kind: event.kind, event: event.id, person: event.person ?? account,
      name: event.person.map { known?.names[$0] ?? AlertReader.shortKey(of: $0) } ?? "", post: nil, text: event.text,
      at: date ?? now)
    alert.satoshis = event.satoshis
    card.words = .news(AlertNotice(alert))
    switch event.kind {
    case .message:
      // Nothing more is said of one, not even to whom it came.
      (link.tab, link.event, link.date, card.owner) = (.messages, event.id, nil, nil)
    case .reply, .mention, .quote: (link.event, link.post, link.date) = (event.id, event.id, date ?? 0)
    // No tab lists it.
    case .post: (link.event, link.post, link.date) = (event.id, event.id, nil)
    // Which post it is about, the server does not say.
    case .repost, .reaction, .zap: (link.event, link.date, link.isActivity) = (event.id, date ?? 0, true)
    }
    card.hasSound = !event.kind.isPassive && !told.wasShown(event.id, to: account, pushed: shown)
    guard let person = event.person, let known else { return }
    if known.isMuted(person, at: now) {
      (card.words, card.hasSound, link.post) = (.muted, false, nil)
    } else if known.mayBeMuted(person), told.told.shownAt(event.id, to: account) == nil {
      // The next look knows everybody who is muted, and tells of it unless they are: it is not told yet. What a look told
      // of already is from nobody muted.
      (card.words, card.hasSound, link.post, card.shown) = (.unsure, false, nil, nil)
    }
  }
}

extension Sequence {
  fileprivate func firstNonNil<Found>(_ find: (Element) -> Found?) -> Found? {
    for element in self { if let found = find(element) { return found } }
    return nil
  }
}
