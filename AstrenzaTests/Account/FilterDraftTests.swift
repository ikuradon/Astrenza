import NostrKit
import NostrTestSupport
import RelayCore
import Sync
import SyncCore
import Testing

@testable import Astrenza

/// A timeline's own filter while it is typed (docs/spec.md, "Timelines").
@MainActor @Suite(.hangCap)
struct FilterDraftTests {
  static let account = TestSigner(label: "filter-me").publicKey
  static let person = TestSigner(label: "filter-person").publicKey
  static let relay = RelayURL("wss://relay.example.com")

  @Test func theFieldsAndTheTextSayTheSame() throws {
    var draft = FilterDraft(account: Self.account)
    #expect(draft.filter == nil, "it would be anybody's posts on no relay in particular")
    draft.fields.people = [Self.person]
    draft.fields.hashtags = "#Nostr、 japan　＃散歩"
    draft.fields.namesAccount = true
    draft.fields.hasReposts = false
    let posts = Filter(
      authors: [Self.person], kinds: [1], tagValues: ["t": ["nostr", "japan", "散歩"], "p": [Self.account.hex]])
    #expect(draft.filter?.posts == posts)
    let fields = draft.fields
    draft.showAsText(true)
    #expect(draft.filter?.posts == posts && draft.hasFields)
    draft.fields = .init()
    draft.showAsText(false)
    #expect(!draft.isText && draft.filter?.posts == posts)
    #expect(HashtagEntry.hashtags(in: draft.fields.hashtags) == HashtagEntry.hashtags(in: fields.hashtags))
    #expect(FilterDraft(account: Self.account, draft.filter).fields == draft.fields, "it opens in the form again")
    draft.fields.hashtags = "nostr a/b"
    #expect(draft.filter == nil, "a word that is no hashtag is not left out silently")
  }

  /// The keyboard's curly quotes are made straight where they stand for the marks of the JSON. Within a value, as a
  /// pasted filter may have them, they belong to it. The words of a search ask for the same as in the field.
  @Test func quotesWithinAValueStayAsTheyAre() {
    let address = "https://example.com/“cats”"
    var draft = FilterDraft(account: Self.account)
    draft.relays = [Self.relay]
    draft.write(##"{"kinds":[1],"#r":["\##(address)"]}"##)
    #expect(draft.problem == nil && draft.filter?.posts.tagValues["r"] == [address])

    draft.write(#"{"kinds":[1],"search":"“harbour lamps” -boats"}"#)
    #expect(draft.problem == nil && draft.filter?.posts.search == #""harbour lamps" -boats"#)
    let typed = FilterDraft(account: Self.account, searching: "“harbour lamps” -boats", on: [Self.relay])
    #expect(draft.filter == typed.filter)
  }

  /// A form that was changed meanwhile is not saved for the person it asked for before.
  @Test func whoWasAskedForBeforeTheFormChangedIsNotFound() async {
    let backend = FakeBackend()
    backend.holdLookups = true
    let timelines = TimelinesModel(
      account: Self.account, store: nil,
      lookUp: { address throws(AccountEntry.Failure) in try await backend.resolve(address) })
    let (person, before, now) = (PersonEntry(), Found(), Found())
    person.text = "somebody@example.com"
    person.find(with: timelines) { before.people.append($0) }
    await eventually { backend.heldLookupCount == 1 }
    person.clear()
    #expect(person.isEmpty && !person.isLooking)
    person.text = "another@example.com"
    person.find(with: timelines) { now.people.append($0) }
    await eventually { backend.heldLookupCount == 2 }
    backend.releaseLookup()
    backend.releaseLookup()
    await eventually { !now.people.isEmpty }
    #expect(before.people.isEmpty)
  }

  @MainActor private final class Found {
    var people: [PublicKey] = []
  }

  /// What the form cannot show stays a text, also when the timeline is changed later.
  @Test func aTextWithMoreThanTheFieldsStaysAText() throws {
    var draft = FilterDraft(account: Self.account)
    draft.showAsText(true)
    draft.write("{“kinds”:[1,7],“#e”:[\"\(String(repeating: "a", count: 64))\"],\"limit\":20}")
    #expect(draft.problem == nil && draft.leftOut == [.kinds, .range] && !draft.hasFields)
    let filter = try #require(draft.filter)
    #expect(filter.posts == Filter(kinds: [1], tagValues: ["e": [String(repeating: "a", count: 64)]]))
    draft.showAsText(false)
    #expect(draft.isText)
    #expect(FilterDraft(account: Self.account, filter).isText)
    draft.write("{\"kinds\":[7]}")
    #expect(draft.problem == .noPosts && draft.filter == nil)
  }

  /// People are 64 digits, as a private key may be: inside a filter they stay, anywhere else they do not.
  @Test func noPrivateKeyStaysInTheText() {
    let person = #"{"authors":["\#(Self.person.hex)"]}"#
    let nsec = "nsec1" + String(repeating: "q", count: 58)
    #expect(!FilterDraft.refusesToKeep(person) && !FilterDraft.refusesToKeep("  {\"kinds\":[1]}"))
    #expect(FilterDraft.refusesToKeep(Self.person.hex) && FilterDraft.refusesToKeep(nsec))
    #expect(FilterDraft.refusesToKeep(#"{"authors":["\#(nsec)"]}"#))
  }

  /// The words go out as they were typed, with straight quotes where the keyboard wrote curly ones, and need a relay:
  /// one the timeline names, or else those a search goes to.
  @Test func aSearchTakesTheWordsAsTheyAre() throws {
    var draft = FilterDraft(account: Self.account)
    draft.fields.search = " cats “two words” -dogs OR lang:en"
    #expect(draft.isSearch && draft.filter == nil && draft.naming([]).filter == nil)
    #expect(draft.naming([BootstrapRelays.indexes[0]]).filter == nil, "it has no posts")
    let named = draft.naming([Self.relay])
    let filter = try #require(named.filter)
    #expect(filter.relays == [Self.relay] && filter.posts.search == " cats \"two words\" -dogs OR lang:en")
    #expect(named.naming([RelayURL("wss://other.example.com")]).relays == [Self.relay], "it names one itself")
    draft.showAsText(true)
    #expect(draft.isSearch && draft.naming([Self.relay]).filter == filter)
    #expect(FilterDraft(account: Self.account, filter).fields.search == filter.posts.search)
    draft.write(#"{"kinds":[1],"search":" "}"#)
    #expect(draft.problem == .invalid(field: "search") && !draft.isSearch)
    let kept = FilterDraft(account: Self.account, searching: "cats", on: [Self.relay])
    #expect(kept.filter?.posts == Filter(kinds: [1], search: "cats"))
    #expect(FilterDraft.refusesToKeep(#"{"search":"\#(Self.person.hex)"}"#), "it could be a private key")
  }

  @Test func aRelayIsAddedOnceAndOnlyOneWithPosts() {
    var draft = FilterDraft(account: Self.account)
    let added = draft.addRelay(" wss://Relay.example.com/ ")
    #expect(added.refusal == nil && added.left.isEmpty)
    #expect(draft.relays == [Self.relay] && draft.filter?.relays == [Self.relay])
    let index = BootstrapRelays.indexes[0].string
    for refused in ["wss://relay.example.com", "https://example.com", "wss" + "://127.0.0.1", index, "nsec1qqqq"] {
      let answer = draft.addRelay(refused)
      #expect(answer.refusal != nil && answer.left == refused)
    }
    #expect(draft.relays == [Self.relay])
  }

  /// Anybody can write what they like into an address: relays on this network are not among the hints.
  @Test func anAddressNamesAList() throws {
    let list = EventCoordinate(kind: 39_089, pubkey: Self.person, identifier: "pack")
    let relays = [
      "ws" + "://192.168.1.2", "wss://relay.example.com", "wss://a.example.com", "wss://b.example.com",
      "wss://c.example.com",
    ]
    let address = try NIP19Entity.naddr(AddressPointer(coordinate: list, relays: relays)).bech32()
    let hints = ["wss://relay.example.com", "wss://a.example.com", "wss://b.example.com"].map(RelayURL.init)
    #expect(TimelineListChoice.list(" nostr:\(address)") == .list(list, hints: hints))
    let article = EventCoordinate(kind: 30_023, pubkey: Self.person, identifier: "pack")
    #expect(try TimelineListChoice.list(NIP19Entity.naddr(AddressPointer(coordinate: article)).bech32()) == nil)
  }
}
