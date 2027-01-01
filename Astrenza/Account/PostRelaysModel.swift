import Compose
import Foundation
import NostrKit
import Observation
import RelayCore
import StoreCore
import Sync
import SyncCore

/// The post whose relays are shown.
struct PostRelaysRequest: Identifiable, Hashable {
  let id: EventID
}

/// Where a post is, as far as this device knows, and what can be done about it: ask the relays, try again, send it on
/// (docs/spec.md, "How a post went out"). The same for everybody's posts.
@MainActor @Observable
final class PostRelaysModel {
  enum Standing: Hashable {
    /// It took the post, sent it to this device, or said that it has it.
    case has
    case waiting
    /// It gave no answer yet, and is asked again.
    case triedAgain
    /// It takes no more posts for the moment, this one or those before it, and is asked again.
    case limited
    case refused
    case silent
    /// It was asked and answered without the post.
    case lacks
    case notAsked
    /// "My relays only" leaves it out.
    case mayNotBeAsked
  }

  struct Line: Identifiable, Hashable {
    let relay: RelayURL
    let standing: Standing
    /// Why it did not take the post, as far as `standing` does not say it.
    var reason: UnsentReason?
    var id: RelayURL { relay }

    var canBePicked: Bool { [.lacks, .notAsked, .mayNotBeAsked, .silent, .refused].contains(standing) }
    /// The ones a broadcast is for without a word of the user: a relay that said no, or nothing, waits for theirs.
    var lacksPost: Bool { [.lacks, .notAsked, .mayNotBeAsked].contains(standing) }
  }

  /// Whether the post can be sent on, and why not.
  enum Reach {
    case unknown, open, authorOnly, notStored
    /// A protected post of the account's own (NIP-70): its write relays may have it, and no other one.
    case ownRelays
  }

  /// Relays asked at a time.
  private static let askedAtOnce = 4

  let post: EventID
  let writer: AccountWriter
  private(set) var reach = Reach.unknown
  /// The relays being asked for the post.
  private(set) var asking: Set<RelayURL> = []
  private(set) var problem: String?
  var typed = ""

  private var isOpen = false
  /// The relays this device has the post from, the account's own for writing, and those typed in here.
  private var sources: [RelayURL] = []
  private var own: [RelayURL] = []
  private var added: [RelayURL] = []
  /// What the relays said here since they were last sent the post.
  private var answers: [RelayURL: PostCheck] = [:]
  /// The sources that answered without the post since: that it came from them says nothing any more.
  private var lost: Set<RelayURL> = []
  private var closed: Set<RelayURL> = []
  private var choices: [RelayURL: Bool] = [:]

  init(post: EventID, writer: AccountWriter) { (self.post, self.writer) = (post, writer) }

  func open() async {
    guard !isOpen else { return }
    isOpen = true
    let post = post
    sources = (await writer.read { try $0.relays(seen: post) } ?? []).sorted()
    let event = try? await writer.stored(post)
    reach = event.map(reach(of:)) ?? .notStored
    if canBroadcast { own = await writer.sync?.writeRelays() ?? [] }
  }

  private func reach(of event: Event) -> Reach {
    guard Broadcast.allows(event, by: writer.account) else { return .authorOnly }
    return event.isProtected ? .ownRelays : .open
  }

  var canBroadcast: Bool { [.open, .ownRelays].contains(reach) }

  // MARK: What is known

  private var sent: [OutboxRelay] { writer.deliveries.posts[post]?.relays ?? [] }

  /// Those it was sent to in the order it was, then the others it came from, then where it could go.
  var lines: [Line] {
    var listed: Set<RelayURL> = []
    let sent = Dictionary(sent.map { ($0.relay, $0) }) { first, _ in first }
    return (self.sent.map(\.relay) + sources + own + added).filter { listed.insert($0).inserted }
      .map { line($0, sent[$0]) }
  }

  private func line(_ relay: RelayURL, _ sent: OutboxRelay?) -> Line {
    let known: Standing? =
      switch answers[relay] {
      case .has: .has
      case .lacks: .lacks
      // It says nothing against what is known.
      case .silent, nil: sources.contains(relay) && !lost.contains(relay) ? .has : nil
      }
    guard let sent, known != .has else {
      let unknown: Standing = answers[relay] == .silent ? .silent : closed.contains(relay) ? .mayNotBeAsked : .notAsked
      return Line(relay: relay, standing: known ?? unknown)
    }
    return switch sent.progress {
    case .taken: Line(relay: relay, standing: known ?? .has)
    case .waiting where Self.reason(sent) == .limited: Line(relay: relay, standing: .limited)
    // Asked anew: what it said the time before is no answer to that.
    case .waiting where sent.attempts == 0: Line(relay: relay, standing: .waiting)
    case .waiting: Line(relay: relay, standing: .triedAgain, reason: Self.reason(sent))
    case .refused: Line(relay: relay, standing: .refused, reason: Self.reason(sent))
    case .givenUp: Line(relay: relay, standing: known ?? .silent, reason: Self.reason(sent))
    }
  }

  private static func reason(_ sent: OutboxRelay) -> UnsentReason? {
    let reason = sent.reason.map(UnsentReason.init)
    return reason == .noAnswer || reason == .said("") ? nil : reason
  }

  // MARK: Asking

  /// Asks every relay listed, but those the post is on its way to.
  func check() async {
    guard asking.isEmpty, let sync = writer.sync else { return }
    let relays = lines.filter { $0.standing != .waiting }.map(\.relay)
    asking = Set(relays)
    for relay in relays { answers[relay] = nil }
    let post = post
    await withTaskGroup(of: (RelayURL, PostCheck?).self) { group in
      var waiting = relays[...]
      func askNext() {
        guard let relay = waiting.popFirst() else { return }
        group.addTask { (relay, await sync.check(post, on: relay)) }
      }
      for _ in 0..<Self.askedAtOnce { askNext() }
      for await (relay, answer) in group {
        asking.remove(relay)
        answers[relay] = answer
        if answer == .lacks { lost.insert(relay) }
        if answer == nil { closed.insert(relay) } else { closed.remove(relay) }
        askNext()
      }
    }
  }

  // MARK: Sending

  func canPick(_ line: Line) -> Bool { canBroadcast && line.canBePicked && mayHavePost(line.relay) }

  private func mayHavePost(_ relay: RelayURL) -> Bool { reach != .ownRelays || own.contains(relay) }

  func isPicked(_ line: Line) -> Bool { canPick(line) && (choices[line.relay] ?? line.lacksPost) }

  /// Where the broadcast goes.
  var picked: [RelayURL] { Array(lines.filter(isPicked).map(\.relay).prefix(Broadcast.relayLimit)) }

  func toggle(_ line: Line) {
    let isPicked = isPicked(line)
    guard isPicked || picked.count < Broadcast.relayLimit else { return }
    choices[line.relay] = !isPicked
  }

  func add() {
    let address = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty else { return }
    do {
      let entry = try OwnRelays.entry(address.contains("://") ? address : "wss://" + address, addedTo: [])
      guard let relay = RouteDiscovery.usableRelay(entry.url) else { return }
      if !lines.contains(where: { $0.relay == relay }) { added.append(relay) }
      choices[relay] = true
      (typed, problem) = ("", nil)
    } catch {
      problem = Self.message(error, address)
    }
  }

  /// An address with a private key in it is never repeated.
  private static func message(_ refusal: OwnRelays.Refusal, _ address: String) -> String {
    if refusal == .containsPrivateKey { return String(localized: "Not added: this holds a private key.") }
    let shown = SettingsModel.echo(address)
    if refusal == .index {
      return String(localized: "Not added: \(shown) only holds profiles and lists. No post can be sent there.")
    }
    return String(localized: "Not added: \(shown) is not the address of a public relay.")
  }

  func broadcast() async { await send(to: picked) }

  /// The relays it was sent to that did not take it.
  var missed: [RelayURL] {
    let sent = Set(sent.map(\.relay))
    return lines.filter { sent.contains($0.relay) && [.refused, .silent, .triedAgain].contains($0.standing) }
      .map(\.relay).filter(mayHavePost)
  }

  /// A post no relay took starts over on all of its relays, as in its row.
  func tryAgain() async {
    if writer.unsent[post] != nil { await writer.retry(post) } else { await send(to: missed) }
  }

  private func send(to relays: [RelayURL]) async {
    guard !relays.isEmpty else { return }
    problem = nil
    do {
      guard let sync = writer.sync else { throw PublishError.stopped }
      await sync.retryAuth()
      try await sync.broadcast(post, to: relays)
      for relay in relays { (answers[relay], choices[relay]) = (nil, nil) }
    } catch PublishError.deleted {
      problem = String(localized: "Its author deleted this post. It is not sent to more relays.")
    } catch PublishError.ended {
      problem = String(
        localized: "Its author gave this post a time limit, which has passed. It is not sent to more relays.")
    } catch {
      problem = String(localized: "The post could not be sent. Try again in a moment.")
    }
  }
}
