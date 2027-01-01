#if DEBUG
  import NostrCrypto
  import NostrKit
  import SyncCore

  /// In the fixture `account-writer-people`: somebody who says much of themselves and follows the account, who wrote the
  /// newest post.
  extension FixtureTimeline {
    static let gardener = 107

    static let people: [Event] = {
      let neighbour = address(.npub(FixtureData.key(5)))
      let bio = [
        "Keeps a garden by the harbour with \(neighbour). #synthetic",
        "The plan: https://garden.example.com/spring/beds",
        "How it began: \(address(.note(reposted.id)))", "And four lines more,", "one after the other,",
        "so that nobody reads them", "by accident.",
      ]
      let profile =
        #"{"name":"Mara Quill","display_name":"Mara of the Garden","nip05":"mara@garden.example.com","#
        + #""about":"\#(bio.joined(separator: "\\n"))","website":"garden.example.com","lud16":"mara@garden.example.com"}"#
      let follows = (2...9).map(FixtureData.key) + [FixtureData.writerKey.publicKey]
      return [
        event(author: gardener, at: start, kind: 0, tags: [], content: profile),
        event(author: gardener, at: start, kind: 3, tags: follows.map { ["p", $0.hex] }, content: ""),
        event(
          author: gardener, at: start + 39 * 600 + 80 * 60, kind: 1, tags: [],
          content: "The first synthetic tulips are out."),
      ]
    }()

    private static func address(_ entity: NIP19Entity) -> String { (try? NostrURI.uri(for: entity)) ?? "" }
  }
#endif
