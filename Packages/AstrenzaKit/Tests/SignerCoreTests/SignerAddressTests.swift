import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import PushCore
import RelayCore
import Testing

@testable import SignerCore

private let signer = TestSigner(label: "signer-own").publicKey

struct BunkerAddressTests {
  @Test func namesTheSignerItsRelaysAndTheSecret() throws {
    let text =
      " bunker://\(signer.hex)?relay=wss%3A%2F%2Frelay.example.com%2Fone&relay=wss://Other.example.com/"
      + "&secret=a%26b%3Dc\n"
    #expect(BunkerAddress.isMeant(by: text))
    let address = try BunkerAddress(text)
    #expect(address.signer == signer)
    #expect(address.relays.map(\.string) == ["wss://relay.example.com/one", "wss://other.example.com"])
    #expect(address.secret?.isSame(as: "a&b=c") == true)
  }

  /// Only `wss`, and nothing in the user's own network but this device: the address comes from a clipboard.
  @Test func leavesOutRelaysItMayNotUse() throws {
    let refused = [
      "home.local", "192.168.0.2:4848", "127.1", "127.0.0.2", "0x7f000001", "[::1]:4848", "signer.localhost",
      "127.0.0.1:0", "127.0.0.1:65536", "127.0.0.1:4848/path", "127.0.0.1.example.com@127.0.0.1", "localhost:1:2",
    ]
    let query =
      refused.map { "relay=wss%3A%2F%2F\($0)&" }.joined()
      + "relay=ws%3A%2F%2F127.0.0.1:4848&relay=ws://relay.example.com&relay=wss://relay.example.com"
    #expect(try BunkerAddress("bunker://\(signer.hex)?\(query)").relays == [RelayURL("wss://relay.example.com")])
    #expect(throws: BunkerAddress.Refusal.noRelay) {
      try BunkerAddress("bunker://\(signer.hex)?relay=ws://relay.example.com&secret=abc")
    }
  }

  /// A signer that is another app on this device: the address the user entered works, and so does the connection kept
  /// from it. Nobody else leads the app there.
  @Test(arguments: ["127.0.0.1:4848", "localhost:4848", "127.0.0.1", "localhost"])
  func takesASignerOnThisDeviceFromTheUserAlone(_ host: String) throws {
    let relay = RelayURL("wss://" + host)
    let address = try BunkerAddress("bunker://\(signer.hex)?relay=wss%3A%2F%2F\(host)%2F&secret=abc")
    #expect(address.relays == [relay] && SignerRelays.areOnThisDevice(address.relays))
    let client = TestSigner(label: "signer-client").accountKey
    let connection = SignerConnection(clientKey: client, signer: signer, relays: address.relays)
    #expect(SignerConnection(stored: connection.stored)?.relays == [relay])
    #expect(SignerCall.relays.answer("[\"\(relay)\"]") == .relays([]))
    #expect(SignerRelays.usable([relay.string]).isEmpty)
    #expect(SignerRelays.forInvitation(bootstrap: [relay.string]).allSatisfy { !$0.isOnThisDevice })
  }

  /// However its name is written, a secret that would be used is known as one, and so is one in an unfinished address.
  @Test(arguments: ["secret", "%73ecret", "se%63%72et", "%73%65%63%72%65%74"])
  func aSecretIsKnownByAnEscapedNameToo(_ name: String) throws {
    let text = "bunker://\(signer.hex)?relay=wss://relay.example.com&\(name)=abc"
    #expect(try BunkerAddress(text).secret?.isSame(as: "abc") == true && BunkerAddress.holdsSecret(text))
    #expect(BunkerAddress.holdsSecret("bunker://\(signer.hex.prefix(9))?\(name)=") && !BunkerAddress.holdsSecret("%7"))
  }

  @Test(arguments: ["bunker://", "bunker://name@example.com?relay=wss://relay.example.com", "nostrconnect://abc"])
  func refusesAnythingElse(_ text: String) {
    #expect(throws: BunkerAddress.Refusal.notAnAddress) { try BunkerAddress(text) }
  }

  @Test func theSecretShowsNowhere() throws {
    let address = try BunkerAddress("bunker://\(signer.hex)?relay=wss://relay.example.com&secret=open-sesame")
    let invitation = SignerInvitation(client: signer, relays: address.relays)
    var dumped = "\(address) \(String(reflecting: address)) \(invitation) \(String(reflecting: invitation))"
    dump(address, to: &dumped)
    dump(invitation, to: &dumped)
    dump(SignerCall.connect(address.secret), to: &dumped)
    #expect(!dumped.contains("open-sesame") && !dumped.contains(invitation.secret.text))
  }
}

struct SignerInvitationTests {
  @Test func readsAsAnAddressWithEverythingASignerNeeds() throws {
    let relays = ["wss://relay.example.com/one", "wss://other.example.com"].map(RelayURL.init)
    let invitation = SignerInvitation(client: signer, relays: relays)
    let components = try #require(URLComponents(string: invitation.address))
    #expect(components.scheme == "nostrconnect" && components.host == signer.hex)
    let items = try #require(components.queryItems)
    #expect(items.filter { $0.name == "relay" }.compactMap(\.value) == relays.map(\.string))
    let values = Dictionary(items.map { ($0.name, $0.value) }) { first, _ in first }
    #expect(values["secret"] == invitation.secret.text && invitation.secret.text.count == 32)
    #expect(values["perms"] == SignerPermissions.text && values["name"] == "Astrenza")
    // Escaped whole, for parsers that split before they decode.
    #expect(invitation.address.contains("relay=wss%3A%2F%2Frelay.example.com%2Fone&"))
    #expect(SignerInvitation(client: signer, relays: relays).secret.text != invitation.secret.text)
  }

  /// The index relays take only lists and profiles.
  @Test func waitsOnTheFirstTwoBootstrapRelaysThatAreNoIndexRelays() {
    let bootstrap = ["wss://purplepag.es", "ws://plain.example.com", "wss://a.example.com", "wss://b.example.com"]
    #expect(
      SignerRelays.forInvitation(bootstrap: bootstrap + ["wss://c.example.com"]).map(\.string)
        == ["wss://a.example.com", "wss://b.example.com"])
    #expect(SignerRelays.forInvitation(bootstrap: []).count == 2)
  }
}

struct SignerPermissionsTests {
  /// Everything the app writes, and AUTH: a kind that is missing here makes the signer ask for each event, or refuse.
  @Test func coverWhatTheAppSigns() throws {
    let me = TestSigner(label: "permissions-me")
    func event(_ kind: Int, _ content: String = "") -> Event {
      me.sign(createdAt: 1_700_000_000, kind: kind, content: content)
    }
    let relays = [RelayListEntry(url: "wss://relay.example.com", read: true, write: true)]
    let pack = me.sign(createdAt: 1, kind: PeopleList.starterPackKind, tags: [["d", "pack"]], content: "")
    let drafts = [
      EventDraft.newPeopleList(titled: "Friends", identifier: "friends", people: [], createdAt: 1),
      try #require(EventDraft.peopleList(pack, with: signer, true, createdAt: 1)),
      try EventDraft.note("hi", createdAt: 1), EventDraft.reaction(to: event(1), createdAt: 1),
      try EventDraft.repost(of: event(1), createdAt: 1), try EventDraft.repost(of: event(20), createdAt: 1),
      try EventDraft.deletion(of: [event(1)], by: me.publicKey, createdAt: 1),
      try #require(EventDraft.followList(nil, following: signer, true, createdAt: 1)),
      try #require(EventDraft.pinList(nil, pinning: event(1).id, by: signer, true, createdAt: 1)),
      try #require(EventDraft.bookmarkList(nil, [BookmarkChange(post: .id(event(1).id), isSet: true)], createdAt: 1)),
      try #require(
        EventDraft.emojiList(
          nil, [.add(EventCoordinate(kind: 30_030, pubkey: signer, identifier: ""), relay: nil)], createdAt: 1)),
      try #require(try EventDraft.relayList(nil, edited: relays, from: [], createdAt: 1)),
      try EventDraft.zapRequest(ZapOrder(ZapTarget(signer), satoshis: 1), lnurl: "", relays: [], createdAt: 1),
      EventDraft.uploadAuthorization(sha256: "", host: "pictures.example.com", now: 100),
    ]
    let own = [
      0, AuthTemplate.kind, GiftWrap.sealKind, RelayLists.messageRelayKind, EventDraft.pushRequestKind,
    ]
    let kinds = Set(drafts.map(\.kind) + own)
    #expect(Set(SignerPermissions.kinds) == kinds)
  }
}
