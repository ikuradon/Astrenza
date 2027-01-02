import AlertCore
import Foundation
import NostrKit
import RelayCore
import Testing

@testable import PushCore

struct PushServerDocumentTests {
  @Test func readsWhatARelayAndAServerSayOfEachOther() throws {
    let relay = try RelayInformationDocument(
      json: try #require(try PushFixtures.read("documents")["relay"]?["body"]).data)
    #expect(relay.pushGateway == "https://push.example.com" && relay.letteredNIPs == ["9a"])
    #expect(relay.supportedNIPs == [1, 11, 42, 65])
    let server = try PushFixtures.server()
    #expect(server.name == "Example Push Gateway" && server.contact == "admin@example.com")
    #expect(server.access == .open && !server.watchesAnyRelay && server.takesBlindedProof)
    #expect(server.wantsProof(from: PushFixtures.bridge))
  }

  @Test(arguments: [("2", PushServerDocument.Unreadable.otherVersion), ("", .otherVersion)])
  func aVersionNobodyKnowsIsNotUsed(_ version: String, _ problem: PushServerDocument.Unreadable) throws {
    #expect(throws: problem) { try PushFixtures.server { $0["version"] = .text(version) } }
  }

  /// A page of something else, an API in the local network or at somebody else's, and a key that is none.
  @Test func somethingElseIsNoPushServer() throws {
    let origin = try #require(PushOrigin("push.example.com"))
    for text in ["<html>", "[]", "{}"] {
      #expect(throws: PushServerDocument.Unreadable.notAPushServer) {
        try PushServerDocument(PushAnswer(status: 200, body: Data(text.utf8)), from: origin)
      }
    }
    for api in [
      "http://push.example.com/v1", "https://192.168.0.1/v1", "https://push.example.com/v1?a=b",
      "https://push.example.net/v1", "https://push.example.com:8443/v1",
    ] {
      #expect(throws: PushServerDocument.Unreadable.notAPushServer) {
        try PushFixtures.server { $0["api"] = .text(api) }
      }
    }
    #expect(throws: PushServerDocument.Unreadable.notAPushServer) {
      try PushFixtures.server { $0["vapid_public_key"] = "AAAA" }
    }
  }

  @Test func anAddressIsReducedToItsOrigin() {
    for text in ["push.example.com", " https://Push.example.com/some/path?a=b ", "https://push.example.com:443"] {
      #expect(PushOrigin(text)?.string == "https://push.example.com")
    }
    #expect(PushOrigin("push.example.com:8443")?.name == "push.example.com:8443")
    for text in ["", "http://push.example.com", "10.0.0.1", "localhost", "https://me@push.example.com"] {
      #expect(PushOrigin(text) == nil)
    }
  }

  /// An exact entry before one with a star, which means the usual port alone; the feature; and a server that names none.
  @Test func takesTheBridgeItListsOrAnyWithTheFeature() throws {
    func takes(_ places: [String]?, _ features: [String] = [], _ bridge: String = "bridge.example.org") throws -> Bool {
      try PushFixtures.server {
        $0["push_origins"] = places.map { .list($0.map { ["origin": .text($0)] }) }
        $0["features"] = .list(features.map(PushJSON.text))
      }.takes(try #require(PushOrigin(bridge)))
    }
    #expect(try takes(["https://bridge.example.org"]) && takes(["https://*.example.org"]) && takes(nil))
    #expect(try takes([], ["bridges"]))
    #expect(try !takes([]) && !takes(["https://*.push.example.com", "https://example.org", "https://*.org.example"]))
    #expect(try !takes(["https://*.example.org"], [], "bridge.example.org:8443"))
    #expect(try !takes(["https://*.example.org"], [], "badexample.org"))
  }

  // MARK: What it offers

  /// A relay may name any server, and a server any relay: only both together count.
  @Test func aRelayIsWatchedOnlyWhenBothSaySo() throws {
    let (other, silent) = (RelayURL("wss://two.example.com"), RelayURL("wss://three.example.com"))
    let server = try PushFixtures.server {
      $0["attached_relays"] = .list(["wss://Relay.example.com:443/", "wss://three.example.com"])
    }
    let offer = PushOffer(
      of: server, by: PushFixtures.bridge, for: AlertChoices(), readRelays: [other, PushFixtures.relay, silent],
      named: [other: server.origin, PushFixtures.relay: server.origin])
    #expect(offer.watched == [PushFixtures.relay] && offer.unwatched == [other, silent])
  }

  @Test func aServerThatOpensOtherRelaysWatchesTheFirstOfTheList() throws {
    let relays = (1...4).map { RelayURL("wss://relay.example.com/\($0)") }
    let server = try PushFixtures.server {
      $0["watches_external"] = true
      $0["limits"] = ["max_read_relays": .number(3)]
    }
    let offer = PushOffer(of: server, by: PushFixtures.bridge, for: AlertChoices(), readRelays: relays, named: [:])
    #expect(offer.watched == Array(relays.prefix(3)))
  }

  /// What it lacks is looked up by the app. Messages need a yes, and posts of chosen people a list of their own.
  @Test func namesWhatItDoesNotHave() throws {
    var choices = AlertChoices()
    choices.kinds = Set(AlertKind.allCases.filter { $0 != .post })
    choices.people = [try #require(PublicKey(hex: String(repeating: "1", count: 64)))]
    let server = try PushFixtures.server { $0["features"] = ["user_auth"] }
    let offer = PushFixtures.offer(server, choices)
    #expect(offer.missing == [.zap, .message, .post] && offer.offersMessages && offer.signsInAsUser)
    #expect(offer.wish.kinds == [.reply, .mention, .quote, .repost, .reaction])
    let agreed = PushFixtures.offer(server, choices, agreed: [.message, .post])
    #expect(agreed.missing == [.zap, .post] && agreed.wish.kinds.contains(.message) && agreed.seesMessages)
  }

  /// Nobody's new posts are asked for where the server has no way to say whose, or before the user agreed.
  @Test func newPostsNeedAServerThatCanBeToldWhose() throws {
    var choices = AlertChoices()
    choices.people = [try #require(PublicKey(hex: String(repeating: "1", count: 64)))]
    let server = try PushFixtures.server {
      $0["preferences"] = ["categories": .list(["reply", "dm"]), "opt_in_categories": .list(["post"])]
    }
    #expect(PushFixtures.offer(server, choices).missing.contains(.post))
    let agreed = PushFixtures.offer(server, choices, agreed: [.post])
    #expect(agreed.offersPosts && agreed.kinds == [.reply, .post] && !agreed.missing.contains(.post))
    // Nobody is chosen yet: whoever is later needs no signature.
    #expect(PushFixtures.offer(server, agreed: [.post]).kinds.contains(.post))
    choices.isOn = false
    #expect(PushFixtures.offer(server, choices, agreed: [.post]).kinds.isEmpty)
  }

  /// "Of the last 100 notifications, 93 were on relays this server watches."
  @Test func saysHowMuchItCouldHaveToldOf() throws {
    let offer = PushFixtures.offer(try PushFixtures.server())
    let other = RelayURL("wss://two.example.com")
    let last = [[PushFixtures.relay, other], [other], []] + Array(repeating: [PushFixtures.relay], count: 17)
    #expect(offer.share(of: (last + [[other]]).map(Set.init)) == PushOffer.Share(seen: 18, all: 21))
    #expect(offer.share(of: last.dropLast().map(Set.init)) == nil)
    // Messages are not among them, and one that has nothing else could have told of none.
    let messages = try PushFixtures.server { $0["preferences"] = ["categories": .list(["dm"])] }
    var choices = AlertChoices()
    choices.kinds.insert(.message)
    let alone = PushFixtures.offer(messages, choices, agreed: [.message])
    #expect(alone.obstacle == nil && alone.share(of: (last + [[other]]).map(Set.init)) == nil)
  }

  /// A server that has nothing else is of use once the user said yes, whoever the account wants to hear from.
  @Test(arguments: [AlertKind.message, .post])
  func messagesOrNewPostsAloneWaitForAYes(_ kind: AlertKind) throws {
    let place = kind == .post ? "opt_in_categories" : "categories"
    let server = try PushFixtures.server { $0["preferences"] = [place: .list([.text(kind.pushCategory)])] }
    var choices = AlertChoices()
    (choices.from, choices.kinds) = (.follows, [.reply, .message])
    let offer = PushFixtures.offer(server, choices)
    #expect(offer.needsYes && offer.obstacle == .nothing)
    let agreed = PushFixtures.offer(server, choices, agreed: [kind])
    #expect(!agreed.needsYes && agreed.obstacle == nil && agreed.kinds == [kind])
    let other = try PushFixtures.server { $0["preferences"] = ["categories": .list(["reaction"])] }
    #expect(!PushFixtures.offer(other, choices).needsYes)
  }

  @Test func saysWhyItCannotBeUsed() throws {
    func obstacle(_ choices: AlertChoices = AlertChoices(), _ change: (inout [String: PushJSON]) -> Void) throws
      -> PushOffer.Obstacle?
    {
      PushFixtures.offer(try PushFixtures.server("push.example.com", change), choices).obstacle
    }
    #expect(try obstacle { _ in } == nil)
    #expect(try obstacle { $0["access"] = "paid" } == .paid)
    #expect(try obstacle { $0["access"] = "closed" } == nil)
    #expect(
      try obstacle {
        $0["push_origins"] = .list([])
        $0["features"] = .list([])
      } == .bridge)
    #expect(try obstacle { $0["preferences"] = ["categories": .list(["dm"])] } == .nothing)
    var follows = AlertChoices()
    follows.from = .follows
    #expect(try obstacle(follows) { _ in } == nil)
    #expect(
      try obstacle(follows) { $0["preferences"] = ["categories": .list(["reply"]), "from": .list(["all"])] } == .follows
    )
    var nothing = AlertChoices()
    nothing.kinds = []
    #expect(try obstacle(nothing) { _ in } == .nothing)
    nothing.isOn = false
    #expect(try obstacle(nothing) { _ in } == .off)
  }
}
