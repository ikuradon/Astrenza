import NostrKit
import NostrTestSupport
import Testing

@testable import ContentParser

private let alice = TestSigner(label: "draft-alice")
private let bob = TestSigner(label: "draft-bob")
private let noteEvent = bob.sign(createdAt: 1, kind: 1, content: "note")
private let neventEvent = bob.sign(createdAt: 2, kind: 1, content: "nevent")
private let relay = "wss://relay.example.com"
private let blob = "https://emoji.example.com/blob.png"

private func uri(_ entity: NIP19Entity) -> String { (try? NostrURI.uri(for: entity)) ?? "" }

private let npubAlice = uri(.npub(alice.publicKey))
private let nprofileBob = uri(.nprofile(ProfilePointer(pubkey: bob.publicKey, relays: [relay])))
private let npubBob = uri(.npub(bob.publicKey))
private let note = uri(.note(noteEvent.id))
private let nevent = uri(.nevent(EventPointer(id: neventEvent.id, relays: [relay], author: bob.publicKey, kind: 1)))
private let neventBare = uri(.nevent(EventPointer(id: neventEvent.id)))
private let article = EventCoordinate(kind: 30_023, pubkey: bob.publicKey, identifier: "article")
private let naddr = uri(.naddr(AddressPointer(coordinate: article, relays: [relay])))

private let upload = MediaAttachment(tag: [
  "imeta", "url https://media.example.com/up.png", "m image/png", "dim 800x600",
  "x " + String(repeating: "ab", count: 32),
])
private let unusedUpload = MediaAttachment(tag: ["imeta", "url https://media.example.com/removed.png", "m image/png"])

private let draft = """
  hi \(npubAlice) and \(nprofileBob), again \(npubBob)
  see \(note) and \(nevent) and \(naddr) and \(neventBare)
  #Nostr #nostr #日本語 :blob: :blob: :other:
  https://media.example.com/up.png https://media.example.com/plain.jpg https://example.com/page
  """

private let both = DraftTags.ReferenceTags(mentions: true, quotes: true)

private func tags(_ text: String = draft, references: DraftTags.ReferenceTags = both) -> [NostrKit.Tag] {
  guard
    case .tags(let tags) = DraftTags.tags(
      for: text, emoji: ["blob": blob], media: [upload, unusedUpload].compactMap { $0 }, references: references)
  else { return [] }
  return tags
}

/// The first two fields of the tag a part must give; nil for a part that names nothing.
private func expectedKey(_ kind: ContentPart.Kind) -> [String]? {
  switch kind {
  case .reference(let reference):
    switch reference.entity {
    case .npub(let key): ["p", key.hex]
    case .nprofile(let pointer): ["p", pointer.pubkey.hex]
    case .note(let id): ["q", id.hex]
    case .nevent(let pointer): ["q", pointer.id.hex]
    case .naddr(let pointer): ["q", pointer.coordinate.description]
    }
  case .hashtag(let hashtag): ["t", hashtag.tagValue]
  case .emoji(let shortcode, _): ["emoji", shortcode]
  case .url(let link): link.attachment == nil ? nil : ["imeta", "url " + link.url]
  case .text: nil
  }
}

/// A part with its reference's relay hints left out: a posted tag may add one.
private func withoutRelays(_ part: ContentPart) -> ContentPart {
  guard case .reference(let reference) = part.kind else { return part }
  var part = part
  part.kind = .reference(NostrReference(entity: reference.entity, relays: [], isQuoteCard: reference.isQuoteCard))
  return part
}

struct DraftTagsTests {
  @Test func eachTagOnceInTheStatedOrder() {
    #expect(
      tags() == [
        ["p", alice.publicKey.hex],
        ["p", bob.publicKey.hex, relay],
        ["q", noteEvent.id.hex],
        ["q", neventEvent.id.hex, relay, bob.publicKey.hex],
        ["q", article.description, relay],
        ["t", "nostr"],
        ["t", "日本語"],
        ["emoji", "blob", blob],
        [
          "imeta", "url https://media.example.com/up.png", "m image/png", "dim 800x600",
          "x " + String(repeating: "ab", count: 32),
        ],
      ])
  }

  @Test func anNeventWithoutAuthorOrRelayIsABareQTag() {
    #expect(tags("x \(neventBare)") == [["q", neventEvent.id.hex]])
    let relayOnly = uri(.nevent(EventPointer(id: neventEvent.id, relays: [relay])))
    #expect(tags("x \(relayOnly)") == [["q", neventEvent.id.hex, relay]])
  }

  @Test(arguments: [
    "my key nostr:\(exampleNsec)", "my key \(exampleNsec)", "KEY \(exampleNsec.uppercased())",
    "見て\(exampleNsec)です", "#tag \(exampleNsec)#tag",
  ])
  func aDraftHoldingAPrivateKeyIsRefused(_ text: String) {
    #expect(
      DraftTags.tags(for: text, emoji: [:], media: [], references: both) == .refused(.containsPrivateKey))
  }

  /// The upload's metadata and the drawn emoji are posted with the draft, so a key in them is refused too; what the
  /// draft does not use is not posted.
  @Test func aPrivateKeyInAPostedUploadOrEmojiIsRefused() throws {
    let url = "https://media.example.com/a.jpg"
    let fields = [
      "alt my key \(exampleNsec)", "summary \(exampleNsec)", "\(exampleNsec) value",
      "fallback \(url)?k=\(exampleNsec)",
    ]
    for field in fields {
      let upload = try #require(MediaAttachment(tag: ["imeta", "url \(url)", field]))
      let outcome = DraftTags.tags(for: "look \(url)", emoji: [:], media: [upload], references: both)
      #expect(outcome == .refused(.containsPrivateKey), "\(field)")
      #expect(DraftTags.tags(for: "look", emoji: [:], media: [upload], references: both) == .tags([]))
    }
    let keyed = ["blob": "https://emoji.example.com/\(exampleNsec).png"]
    #expect(
      DraftTags.tags(for: "hi :blob:", emoji: keyed, media: [], references: both) == .refused(.containsPrivateKey))
    #expect(DraftTags.tags(for: "hi", emoji: keyed, media: [], references: both) == .tags([]))
  }

  /// A draft is kept in the store, where a private key never goes.
  @Test func aDraftIsKeptWithoutItsPrivateKeys() {
    #expect(DraftTags.withoutPrivateKeys("見て \(exampleNsec)です nostr:\(exampleNsec)") == "見て です nostr:")
    #expect(DraftTags.withoutPrivateKeys("nothing to hide, nsec1") == "nothing to hide, nsec1")
  }

  @Test func somethingShorterThanAKeyIsNoRefusal() {
    #expect(!DraftTags.containsPrivateKey(String(exampleNsec.dropLast(5))))
    #expect(!DraftTags.containsPrivateKey("nsec1 is the private key prefix"))
    #expect(!DraftTags.containsPrivateKey(npubAlice))
  }

  /// Every tag comes from one part and every part that names something has its tag, so posting and the timeline agree.
  @Test func theTagsAgreeWithTheDraftsPartsOneForOne() {
    let content = DraftTags.content(
      of: draft, emoji: ["blob": blob], media: [upload, unusedUpload].compactMap { $0 })
    let built = tags()
    let expected = Set(content.parts.compactMap { expectedKey($0.kind) })
    #expect(Set(built.map { Array($0.fields.prefix(2)) }) == expected)
    #expect(built.count == expected.count)
  }

  /// The posted event, with or without the reference tags, parses into the same parts as the draft did; a tag only
  /// adds its relay hint to a reference.
  @Test(arguments: [both, DraftTags.ReferenceTags(mentions: false, quotes: false)])
  func thePostedEventParsesLikeTheDraft(_ references: DraftTags.ReferenceTags) {
    let media = [upload, unusedUpload].compactMap { $0 }
    let draftContent = DraftTags.content(of: draft, emoji: ["blob": blob], media: media)
    let posted = alice.sign(createdAt: 3, kind: 1, tags: tags(references: references), content: draft)
    let postedContent = NoteContent(event: posted)
    #expect(postedContent.parts.map(withoutRelays) == draftContent.parts.map(withoutRelays))
    #expect(postedContent.media == draftContent.media)
    #expect(postedContent.link == draftContent.link)
    #expect(postedContent.quote == draftContent.quote)
    #expect(DraftTags.tags(for: postedContent, references: references) == tags(references: references))
  }

  @Test func withoutReferenceTagsOnlyTheOtherTagsAreBuilt() {
    let built = tags(references: DraftTags.ReferenceTags(mentions: false, quotes: false))
    #expect(built.map { $0.name ?? "" } == ["t", "t", "emoji", "imeta"])
    #expect(tags(references: DraftTags.ReferenceTags(mentions: true, quotes: false)).filter { $0.name == "q" }.isEmpty)
    #expect(tags(references: DraftTags.ReferenceTags(mentions: false, quotes: true)).filter { $0.name == "p" }.isEmpty)
  }

  /// The tags follow the display caps: an emoji past the first 50 drawn or the first 20 shortcodes gets no tag.
  @Test func anEmojiPastTheDisplayCapsGetsNoTag() {
    let emoji = Dictionary(uniqueKeysWithValues: (0..<21).map { ("e\($0)", blob) }).merging(["b": blob]) { $1 }
    func emojiTags(_ text: String) -> [String] {
      guard
        case .tags(let tags) = DraftTags.tags(
          for: text, emoji: emoji, media: [], references: DraftTags.ReferenceTags(mentions: false, quotes: false))
      else { return [] }
      return tags.filter { $0.name == "emoji" }.compactMap { $0.value }
    }
    #expect(emojiTags(String(repeating: ":e0:", count: 50) + ":b:") == ["e0"])
    #expect(emojiTags(String(repeating: ":e0:", count: 49) + ":b:") == ["e0", "b"])
    #expect(emojiTags((0..<21).map { ":e\($0):" }.joined()) == (0..<20).map { "e\($0)" })
  }

  @Test func anUploadTheTextNoLongerHoldsIsNotPostedOrShown() {
    let content = DraftTags.content(of: "no url", emoji: [:], media: [upload].compactMap { $0 })
    #expect(content.media.isEmpty)
    #expect(tags("no url") == [])
  }
}
