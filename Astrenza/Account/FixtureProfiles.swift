#if DEBUG
  import CoreGraphics
  import HTTPFetch
  import NostrKit
  import ResolverCore
  import Sync
  import SyncCore

  /// The newest posts of the fixtures `account-banners` and `account-banners-mobile`: by people whose profiles have a
  /// banner, hills with a sky, a white one and a black one. The account's own has hills too. On mobile data all of them
  /// wait for a tap, and none ever loads.
  extension FixtureTimeline {
    static let bannered: [Event] =
      [(2, 60, "hills"), (3, 59, "white"), (4, 58, "black"), (1, -20_000, "own")].flatMap { author, minutes, banner in
        let time = start + 39 * 600 + Int64(minutes) * 60
        // The one with the white banner has no picture, and is a planet.
        let picture = author == 3 ? "" : #""picture":"\#(address("face-\(author).jpg"))","#
        let name = author == 1 ? "Example Reader" : "Example Author \(author)"
        let bio = (1...6).map { "Line \($0) of a synthetic bio, long enough to wrap." }.joined(separator: "\\n")
        return [
          event(
            author: author, at: start + 1, kind: 0, tags: [],
            content: #"{"name":"\#(name)","about":"\#(bio)",\#(picture)"banner":"\#(address("\(banner).jpg"))"}"#),
          event(author: author, at: time, kind: 1, tags: [], content: "A post by somebody with a banner."),
        ]
      }

    @MainActor static func keepBanners() {
      FixturePictures.keepPicture(1, for: address("hills.jpg"))
      FixturePictures.keepPicture(3, for: address("own.jpg"))
      for (name, white) in [("white", 1), ("black", 0)] as [(String, CGFloat)] {
        if let plain = plain(white) { FixturePictures.keep(DecodedImage(cgImage: plain), for: address("\(name).jpg")) }
      }
      for author in [1, 2, 4] {
        guard let face = FixturePictures.photo(author * 2).flatMap({ ImageThumbnail.decode($0, maximumPixelSize: 240) })
        else { continue }
        FixturePictures.keep(face, for: address("face-\(author).jpg"), as: [.avatar])
      }
    }

    /// The people of `account-newer-profiles`, who wrote its newest posts. The first has nothing stored; of the second an
    /// older profile is, with other pictures. The relay answers for them in every mode, so they must be nobody of
    /// another fixture (those of `FixtureTimeline.rows` are 101 to 104).
    static let slowlyAnswered = [FixtureData.key(105), FixtureData.key(106)]
    static let olderProfiles: [Event] = [
      profile(106, at: 1, name: "Example Old Name", bio: "The synthetic bio of a year ago.", picture: "old"),
      follows(106, at: 1, 12),
      event(author: 106, at: start + 40 * 600, kind: 1, tags: [], content: "A post by somebody with a newer profile."),
      event(author: 105, at: start + 40 * 600 + 60, kind: 1, tags: [], content: "A post by somebody not known yet."),
    ]
    /// What only a relay has of them.
    fileprivate static let newerProfiles: [Event] = [
      profile(105, at: 2, name: "Example Stranger", bio: "A synthetic bio nobody had here.", picture: "new"),
      follows(105, at: 2, 34),
      profile(
        106, at: 2, name: "Example New Name", bio: "The synthetic bio of today.\\nWith a line more.", picture: "new"),
      follows(106, at: 2, 56),
    ]

    private static func profile(_ author: Int, at time: Int64, name: String, bio: String, picture: String) -> Event {
      event(
        author: author, at: start + time, kind: 0, tags: [],
        content: #"{"name":"\#(name)","about":"\#(bio)","picture":"\#(address("face-\(picture).jpg"))","#
          + #""banner":"\#(address("banner-\(picture).jpg"))"}"#)
    }

    private static func follows(_ author: Int, at time: Int64, _ count: Int) -> Event {
      event(
        author: author, at: start + time, kind: 3, tags: (1...count).map { ["p", FixtureData.key($0).hex] }, content: ""
      )
    }

    @MainActor static func keepOldAndNewPictures() {
      for (name, number) in [("old", 2), ("new", 4)] {
        FixturePictures.keepPicture(number - 1, for: address("banner-\(name).jpg"))
        guard let face = FixturePictures.photo(number).flatMap({ ImageThumbnail.decode($0, maximumPixelSize: 240) })
        else { continue }
        FixturePictures.keep(face, for: address("face-\(name).jpg"), as: [.avatar])
      }
    }

    private static func address(_ name: String) -> String { "https://media.example.com/profiles/\(name)" }

    private static func plain(_ white: CGFloat) -> CGImage? {
      guard
        let context = CGContext(
          data: nil, width: 1_500, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return nil }
      context.setFillColor(gray: white, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 1_500, height: 500))
      return context.makeImage()
    }
  }

  extension FixtureSync {
    func lookUpProfiles(_ authors: [PublicKey], for place: IndexLookups.Place) -> ProfileLookupResult {
      ProfileLookupResult(notFound: Set(authors).subtracting(FixtureTimeline.slowlyAnswered))
    }

    /// The profile and the follow list of one of `FixtureTimeline.slowlyAnswered`, after four seconds; `nil` for any
    /// other question.
    func newerProfile(_ spec: QuerySpec) -> AsyncStream<QueryUpdate>? {
      let newer = FixtureTimeline.newerProfiles.filter { spec.kinds.contains($0.kind) && spec.authors == [$0.pubkey] }
      guard !newer.isEmpty else { return nil }
      let (stream, continuation) = AsyncStream.makeStream(of: QueryUpdate.self)
      Task {
        try? await Task.sleep(for: .seconds(4))
        self.stored(newer)
        continuation.yield(.ended(.complete))
      }
      return stream
    }
  }
#endif
