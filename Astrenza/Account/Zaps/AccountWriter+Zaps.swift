import Compose
import HomeTimeline
import NostrCrypto
import NostrKit
import RelayCore
import StoreCore
import SyncCore
import TimelineSources
import ZapCore

/// Whom the zap sheet is open for: a person, or the author of a post for that post.
struct ZapSubject: Identifiable, Hashable {
  let person: PublicKey
  let post: EventID?
  /// The amount the sheet starts with; nil: its first one.
  var satoshis: Int64?
  var id: ZapSubject { self }
}

/// What the store knows of whom a zap is for.
struct ZapPerson {
  var profile: ProfileMetadata?
  /// The name the user gave them.
  var petname: String?
  var address: LightningAddress?
  /// The post, while it is stored.
  var post: Event?

  /// On one line, without what would reorder the text around it.
  @MainActor func name(of person: PublicKey) -> String {
    (petname ?? HomeProfile(name: profile?.shownName, picture: nil).name).map(NotSentSection.line)
      ?? HomeKeyLabel.short(person)
  }
}

extension AccountWriter {
  /// Opens the zap sheet, or says why the account cannot zap. Nobody zaps themselves.
  func zap(_ person: PublicKey, for post: EventID? = nil, satoshis: Int64? = nil) {
    guard ZapFeature.isOn, person != account else { return }
    guard canWrite else {
      problem = .readOnly
      return
    }
    zapping = ZapSubject(person: person, post: post, satoshis: satoshis)
  }

  /// The zap sheet closed, however it did.
  func zapSheetClosed() {
    zapSheet?.cancel()
    zapSheet = nil
    sheetClosed()
  }

  /// What became of a payment: the sheet says it that made it, and an alert once that is closed.
  func zapEnded(_ payment: ZapPayment, _ end: ZapEnd) async {
    guard zapSheet?.shows(payment) != true, let person = payment.recipient else { return }
    let name = await zapPerson(ZapSubject(person: person, post: nil)).name(of: person)
    tell(.zap(ZapNews(satoshis: payment.satoshis, name: name, end: end)))
  }

  func zapPerson(_ subject: ZapSubject) async -> ZapPerson {
    var person = ZapPerson()
    person.petname = petnames.names[subject.person]
    let filter = Filter(authors: [subject.person], kinds: [0], limit: 1)
    if let stored = await read({ try $0.events(matching: filter).first }) {
      person.profile = ProfileMetadata(event: stored)
      person.address = LightningAddress(profile: stored.content)
    }
    if let post = subject.post { person.post = try? await stored(post) }
    return person
  }

  /// Asks the relays for the person's newest profile, since money goes to the address in it, and for the relays they
  /// read, where the receipt goes. For `limit` at most: then what is stored counts.
  func askForZapPerson(_ person: PublicKey, limit: Duration = .seconds(4)) async {
    guard let sync else { return }
    let spec = QuerySpec(authors: [person], kinds: [0, RelayLists.relayListKind], pages: 1, recordsCoverage: false)
    await withTaskGroup { group in
      group.addTask {
        for await case .ended in await sync.query(spec, readsLocal: false) { break }
      }
      group.addTask { try? await Task.sleep(for: limit) }
      await group.next()
      group.cancelAll()
    }
  }

  /// The signed wish to zap (NIP-57). It names the relays for the receipt: those the person reads, and the account's own.
  func zapRequest(_ order: ZapOrder, to address: LightningAddress) async throws(WriteProblem) -> Event {
    let relays = await zapRelays(order.target.recipient)
    guard !relays.isEmpty else { throw .noWriteRelays }
    let draft: EventDraft
    do {
      draft = try .zapRequest(order, lnurl: address.lnurl, relays: relays, createdAt: clock())
    } catch { throw .refused(error) }
    return try await signed(draft)
  }

  private func zapRelays(_ person: PublicKey) async -> [RelayURL] {
    let filter = Filter(authors: [person, account], kinds: [RelayLists.relayListKind, RelayLists.contactListKind])
    let lists = await read { try $0.events(matching: filter) } ?? []
    let theirs = QueryPlanner.readRelays(of: person, lists: lists).prefix(Self.zapRelaysOfEach)
    let own = QueryPlanner.readRelays(of: account, lists: lists).prefix(Self.zapRelaysOfEach)
    let relays = theirs + own.filter { !theirs.contains($0) }
    if !relays.isEmpty { return Array(relays) }
    return Array((await sync?.writeRelays() ?? []).prefix(Self.zapRelaysOfEach))
  }

  /// They travel in an address, which some servers cut.
  private static let zapRelaysOfEach = 4
}
