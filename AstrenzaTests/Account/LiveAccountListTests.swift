import AccountKeys
import Compose
import DirectMessages
import Foundation
import MediaServerCore
import NostrKit
import NostrTestSupport
import Pictures
import RelayCore
import Store
import StoreCore
import Sync
import Testing
import TimelineSources
import WalletCore
import ZapCore

@testable import Astrenza

/// The list of accounts in the production backend, and what is left of an account that is taken off it.
@MainActor
struct LiveAccountListTests {
  static let relay = RelayURL("wss://relay.example.com")
  let files = LiveAccountBackendTests()
  let alice = TestSigner(label: "list-alice")
  let bob = TestSigner(label: "list-bob")

  /// Both on the list, with a key and a store.
  func backend() throws -> LiveAccountBackend {
    let backend = try files.backend()
    for signer in [alice, bob] {
      try backend.keys.save(signer.accountKey, for: signer.publicKey)
      backend.currentAccount = signer.publicKey
      try backend.save(SyncSettings(), for: signer.publicKey)
    }
    return backend
  }

  /// The version before kept the accounts sorted by key; the ones added since follow them.
  @Test func theListKeepsTheOrderOfAdding() throws {
    defer { files.cleanUp() }
    let earlier = [FixtureData.key(5), FixtureData.key(9)]
    let defaults = try #require(UserDefaults(suiteName: files.suite))
    defaults.set(earlier.map(\.hex), forKey: LiveAccountBackend.confirmedAccountsKey)
    defaults.set(earlier[1].hex, forKey: LiveAccountBackend.currentAccountKey)
    let backend = try files.backend()
    #expect(backend.accounts == earlier)
    for number in [7, 3, 5] { backend.currentAccount = FixtureData.key(number) }
    backend.currentAccount = nil
    #expect(try files.backend().accounts == earlier + [FixtureData.key(7), FixtureData.key(3)])
  }

  /// Kept over a launch, with the account shown as it was; a list that lacks one takes no account off the device.
  @Test func theListIsPutInOrder() throws {
    defer { files.cleanUp() }
    let backend = try backend()
    backend.reorder([bob.publicKey, alice.publicKey])
    backend.reorder([alice.publicKey])
    let next = try files.backend()
    #expect(next.accounts == [bob.publicKey, alice.publicKey] && next.currentAccount == bob.publicKey)
  }

  @Test func anEntrySaysWhatIsStored() async throws {
    defer { files.cleanUp() }
    let backend = try backend()
    let store = try backend.store(for: alice.publicKey)
    let profile = alice.sign(
      createdAt: 10, kind: 0, content: #"{"name":"Alice","picture":"https://example.com/alice.png"}"#)
    _ = try store.insert([try #require(VerifiedEvent(verifying: profile))], from: nil)
    for (second, progress) in [(11, OutboxRelay.Progress.waiting), (12, .waiting), (13, .refused), (14, .taken)] {
      let post = alice.sign(createdAt: Int64(second), kind: 1, content: "post \(second)")
      let entry = OutboxEntry(
        event: post, createdAt: post.createdAt, relays: [OutboxRelay(relay: Self.relay, progress: progress)],
        isPlanned: true)
      _ = try store.insert(try #require(VerifiedEvent(verifying: post)), outbox: entry, dropping: [])
    }
    try store.saveDraft("not posted", at: .reply(to: profile.id), account: alice.publicKey)
    // For two people, so with two wraps to send, but one message.
    let messages = try backend.messageBox(for: alice.publicKey)
    try await messages.load()
    let group = Conversation([bob.publicKey, FixtureData.key(5)], without: alice.publicKey)
    try await messages.write("not sent", to: group)
    try await messages.saveDraft("not finished", of: group)
    #expect(
      await backend.entry(for: alice.publicKey)
        == AccountListEntry(
          account: alice.publicKey, name: "Alice", picture: "https://example.com/alice.png", canWrite: true, waiting: 2,
          failed: 1, drafts: 2, messages: 1))
    #expect(await backend.entry(for: bob.publicKey) == AccountListEntry(account: bob.publicKey, canWrite: true))

    // The key is taken away, and the messages with it.
    let sealed = try files.vaults.vault(for: alice.publicKey).seal(Data("text".utf8), as: "name")
    await messages.close()
    try backend.forgetMessages(of: alice.publicKey)
    #expect(files.vaults.vault(for: alice.publicKey).open(sealed, as: "name") == nil)
    let left = await backend.entry(for: alice.publicKey)
    #expect(left.messages == 0 && left.drafts == 1 && left.waiting == 2)
  }

  /// The question before a removal says what only this device has, also for an account that can only read: afterwards
  /// nobody can find out what became of a payment.
  @Test func anEntrySaysWhatIsConnectedAndNotKnownYet() async throws {
    defer { files.cleanUp() }
    let backend = try files.backend()
    let account = alice.publicKey
    backend.currentAccount = account
    #expect(!(await backend.entry(for: account).removalWarning.contains("wallet")))
    let wallet = try WalletConnection(FixtureWallet.address)
    files.wallets.save(wallet, for: account)
    let server = try #require(MediaServerAddress("media.example.com"))
    files.mediaServer.signIns.save(MediaServerSignIn(server: server), for: account)
    let (servers, address) = (FixtureZapServers(), try #require(LightningAddress("bob@example.com")))
    let request = alice.sign(createdAt: 1, kind: 9_734, content: "")
    let invoice = try await servers.invoice(
      for: request, amount: 21_000, from: try await servers.service(of: address), of: address
    ) { 1 }
    let payment = ZapPayment(
      invoice, amount: 21_000, recipient: bob.publicKey, post: nil, wallet: wallet.wallet, startedAt: 1)
    try ZapBook(records: backend.records(for: account), account: account).save([payment])

    let entry = await backend.entry(for: account)
    #expect(entry.hasWallet && entry.hasMediaServer && entry.openPayments == 1)
    #expect(entry.removalWarning.contains("Its wallet and its preview server are disconnected."))
    #expect(entry.removalWarning.contains("not known yet whether every payment was made. Look in your wallet first"))
  }

  /// A damaged file must not take the account off the list, where it can be removed.
  @Test func aStoreThatCannotBeOpenedStillListsTheAccount() async throws {
    defer { files.cleanUp() }
    let account = alice.publicKey
    try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
    try Data(repeating: 7, count: 4096).write(to: files.directory.appending(path: "\(account.hex).sqlite"))
    let backend = try files.backend()
    backend.currentAccount = account
    #expect(backend.accounts == [account])
    #expect(await backend.entry(for: account) == AccountListEntry(account: account))
    try backend.removeAccount(account)
    #expect(files.files().isEmpty)
  }

  /// Key, files and place on the list go; the other account keeps all of its own. A read that comes late, from whoever
  /// still holds the store or asks for it again, gets an error and makes no file.
  @Test func removingAnAccountLeavesNothingOfIt() async throws {
    defer { files.cleanUp() }
    let backend = try backend()
    let (gone, kept) = (bob.publicKey, alice.publicKey)
    for account in [gone, kept] {
      try backend.drafts(for: account).saveDraft("a draft", at: .newPost, account: account)
      try addPicture(to: .newPost, of: account, in: backend)
    }
    let links = try [gone, kept].map { try keepLinks(of: $0, in: backend) }
    let planets = [gone, kept].map { LaunchOwnPlanet.file(of: $0.hex, in: files.caches) }
    for planet in planets { try Data([1]).write(to: planet) }
    let defaults = try #require(UserDefaults(suiteName: files.suite))
    LaunchDiary.change(in: defaults) { $0.planet = gone.hex }
    let held = try backend.store(for: gone)
    let pictures = try backend.pictures(for: gone).files
    try Data().write(to: files.directory.appending(path: "\(gone.hex).sqlite-wal"))
    try backend.removeAccount(gone)

    #expect(backend.accounts == [kept] && backend.currentAccount == nil)
    #expect(try !backend.keys.hasKey(for: gone) && backend.keys.hasKey(for: kept))
    #expect(links[0].read() == nil && links[1].read() != nil)
    #expect((try? Data(contentsOf: planets[0])) == nil && (try? Data(contentsOf: planets[1])) != nil)
    #expect(LaunchDiary.stored(in: defaults).planet == nil)
    #expect(throws: (any Error).self) { try held.events(matching: Filter(kinds: [1])) }
    #expect(throws: (any Error).self) { try held.saveDraft("late", at: .newPost, account: gone) }
    #expect(throws: AccountNotListed.self) { try backend.timelineStore(for: gone) }
    // A picture that was still being drawn.
    let late = try FixturePictures.pick(2).get()
    #expect(throws: (any Error).self) { try pictures.write(late, at: .newPost) }
    #expect(throws: AccountNotListed.self) { try backend.pictures(for: gone) }
    #expect(throws: AccountNotListed.self) { try OutboxSender(account: gone, backend: backend) }
    #expect(backend.settings(for: gone) == SyncSettings())
    #expect(await backend.entry(for: gone) == AccountListEntry(account: gone))
    #expect(files.files() == ["\(kept.hex).pictures", "\(kept.hex).sqlite"])
    #expect(try backend.drafts(for: kept).draft(at: .newPost, account: kept) == "a draft")
    #expect(try backend.pictures(for: kept).files.pictures(at: .newPost).count == 1)

    // Added again, it starts empty.
    _ = try backend.makeSync(account: gone, settings: SyncSettings())
    backend.currentAccount = gone
    #expect(try backend.drafts(for: gone).draft(at: .newPost, account: gone) == nil)
    #expect(try backend.pictures(for: gone).files.places().isEmpty)
  }

  /// What the lists of the account learned of links and pictures.
  private func keepLinks(of account: PublicKey, in backend: LiveAccountBackend) throws -> LinkMemoryFile {
    let file = try #require(backend.linkFile(for: account))
    file.write(HomeLinkMemory().kept)
    #expect(file.read() != nil)
    return file
  }

  private func addPicture(to place: DraftPlace, of account: PublicKey, in backend: LiveAccountBackend) throws {
    let (files, picture) = (try backend.pictures(for: account).files, try FixturePictures.pick(1).get())
    try files.write(picture, at: place)
    try files.save([DraftPicture(picture)], at: place)
  }

  /// A draft of pictures alone is lost with the account like any other, so the question before that counts it.
  @Test func aDraftWithoutATextCounts() async throws {
    defer { files.cleanUp() }
    let backend = try backend()
    let account = alice.publicKey
    let answered = DraftPlace.reply(to: try #require(EventID(hex: String(repeating: "7", count: 64))))
    try backend.drafts(for: account).saveDraft("a draft", at: .newPost, account: account)
    for place in [.newPost, answered] { try addPicture(to: place, of: account, in: backend) }
    #expect(await backend.entry(for: account).drafts == 2)
  }

  @Test func aKeychainThatRefusesDeletesNothing() throws {
    defer { files.cleanUp() }
    let locked = LockableKeyStore(locked: true)
    try locked.keep(bob.accountKey)
    let backend = LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: files.suite)), directory: files.directory,
      caches: files.caches, keys: locked)
    backend.currentAccount = bob.publicKey
    try backend.drafts(for: bob.publicKey).saveDraft("a draft", at: .newPost, account: bob.publicKey)
    #expect(throws: AccountKeyError.self) { try backend.removeAccount(bob.publicKey) }
    #expect(backend.accounts == [bob.publicKey] && backend.currentAccount == bob.publicKey)
    #expect(try backend.drafts(for: bob.publicKey).draft(at: .newPost, account: bob.publicKey) == "a draft")
    locked.unlock()
    #expect(try locked.hasKey(for: bob.publicKey))
  }

  /// The app ended between taking the account off the list and deleting its files.
  @Test func theNextLaunchDeletesWhatACrashLeft() throws {
    defer { files.cleanUp() }
    let first = try backend()
    try Data().write(to: files.directory.appending(path: "\(bob.publicKey.hex).sqlite-journal"))
    try addPicture(to: .newPost, of: bob.publicKey, in: first)
    let links = try [bob, alice].map { try keepLinks(of: $0.publicKey, in: first) }
    let defaults = try #require(UserDefaults(suiteName: files.suite))
    defaults.set([alice.publicKey.hex], forKey: LiveAccountBackend.confirmedAccountsKey)
    defaults.set(alice.publicKey.hex, forKey: LiveAccountBackend.currentAccountKey)
    LaunchDiary.change(in: defaults) { $0.planet = bob.publicKey.hex }
    #expect(try files.backend().accounts == [alice.publicKey])
    #expect(LaunchDiary.stored(in: defaults).planet == nil)
    #expect(files.files() == ["\(alice.publicKey.hex).sqlite"])
    LaunchDiary.change(in: defaults) { $0.planet = alice.publicKey.hex }
    #expect(try files.backend().accounts == [alice.publicKey])
    #expect(LaunchDiary.stored(in: defaults).planet == alice.publicKey.hex)
    #expect(links[0].read() == nil && links[1].read() != nil)
  }
}
