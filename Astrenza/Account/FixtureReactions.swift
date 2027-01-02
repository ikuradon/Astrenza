#if DEBUG
  import HTTPFetch
  import HomeTimeline
  import NostrKit
  import UIKit

  /// What people did with the fixture note (`FixtureTimeline.reposted`), and the account's own custom emoji: only in the
  /// modes that end in `-reactions`. By nobody who is followed, so Home shows no row of it.
  extension FixtureTimeline {
    static func everyReaction(of account: PublicKey) -> [Event] {
      reactions + aroundRepost + emoji(of: account) + crowd(of: account, now: Int64(Date.now.timeIntervalSince1970))
    }

    static let cat = CustomEmoji(tag: ["emoji", "synthetic_cat", "https://media.example.com/cat.png"])
    /// The same picture from a set that the account does not have.
    private static let petCat = CustomEmoji(
      tag: ["emoji", "synthetic_cat", "https://media.example.com/cat.png", petSet])
    private static let emojiMaker = 142
    private static let petSet = emojiSet("pets")
    private static func emojiSet(_ name: String) -> String {
      "\(EmojiLists.setKind):\(FixtureData.key(emojiMaker).hex):\(name)"
    }
    private static let bird = CustomEmoji(tag: ["emoji", "synthetic_bird", "https://media.example.com/bird.png"])
    private static let fish = CustomEmoji(tag: ["emoji", "synthetic_fish", "https://media.example.com/fish.png"])

    static let reactions: [Event] = {
      let target: [Tag] = [["e", reposted.id.hex], ["p", reposted.pubkey.hex]]
      func reaction(_ author: Int, _ content: String, _ emoji: CustomEmoji? = nil) -> Event {
        event(
          author: author, at: start - 100 + Int64(author), kind: 7, tags: target + [emoji?.tag].compactMap(\.self),
          content: content)
      }
      let hearts = (124...135).map { reaction($0, $0.isMultiple(of: 2) ? "+" : "\u{2764}\u{FE0F}") }
      let parties = (136...138).map { reaction($0, "\u{1F389}") }
      let reposts = [124, 139].map { event(author: $0, at: start - 50, kind: 6, tags: target, content: "") }
      // As a client that knew no `q` tag yet quotes.
      let quote = event(
        author: 143, at: start - 40, kind: 1, tags: [["e", reposted.id.hex, "", "mention"]],
        content: "A synthetic quote by an older client.")
      return hearts + parties + [reaction(140, ":synthetic_cat:", petCat), reaction(141, "\u{1F525}")] + reposts + [
        quote
      ]
    }()

    /// One of those who reposted the note, and what they wrote before and after it.
    private static let aroundRepost: [Event] = {
      let name = event(author: 139, at: start, kind: 0, tags: [], content: #"{"name":"Example Person 139"}"#)
      let posts = (1...16).map { number in
        event(
          author: 139, at: start - 50 + Int64(number * 2 - 17) * 300, kind: 1, tags: [],
          content: "Synthetic words \(number) around a repost, long enough to stand on two lines of a phone.")
      }
      return [name] + posts
    }()

    /// The emoji list of an account, which names a set by somebody else and one that nobody has, and another set of that
    /// person, with two emoji of one name.
    static func emoji(of account: PublicKey) -> [Event] {
      let maker = emojiMaker
      let sets = ["sea", "nowhere"].map { ["a", emojiSet($0)] as Tag }
      let other: Tag = ["emoji", "synthetic_bird", "https://media.example.com/fish.png"]
      let list = event(
        author: maker, at: start + 1, kind: EmojiLists.listKind, tags: [bird?.tag].compactMap(\.self) + sets,
        content: "")
      return [
        Event(
          id: list.id, pubkey: account, createdAt: list.createdAt, kind: list.kind, tags: list.tags, content: "",
          sig: list.sig),
        event(author: maker, at: start, kind: 0, tags: [], content: #"{"name":"Example Person \#(maker)"}"#),
        event(
          author: maker, at: start, kind: EmojiLists.setKind,
          tags: [["d", "sea"], ["title", "Synthetic sea"], fish?.tag, cat?.tag].compactMap(\.self), content: ""),
        event(
          author: maker, at: start, kind: EmojiLists.setKind,
          tags: [["d", "pets"], ["title", "Synthetic pets"], cat?.tag, bird?.tag, other].compactMap(\.self),
          content: ""),
      ]
    }

    /// The lists show the pictures as if they had been loaded.
    @MainActor static func keepEmojiPictures() {
      for (emoji, symbol, colour) in [
        (cat, "cat.fill", UIColor.systemOrange), (bird, "bird.fill", .systemTeal), (fish, "fish.fill", .systemIndigo),
      ] {
        let image = UIImage(systemName: symbol)?.withTintColor(colour, renderingMode: .alwaysOriginal)
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { _ in
          image?.draw(in: CGRect(x: 4, y: 8, width: 56, height: 48))
        }
        guard let emoji, let picture = ImageThumbnail.decode(drawn, maximumPixelSize: 128) else { continue }
        FixturePictures.keep(picture, for: emoji.imageURL, as: [.emoji])
      }
    }
  }
#endif
