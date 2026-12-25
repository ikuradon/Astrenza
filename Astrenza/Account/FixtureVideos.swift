#if DEBUG
  import AVFoundation
  import Foundation
  import NostrKit

  /// Videos for the fixture account and the tests, without network: a clip of twenty seconds and a file the system has no
  /// decoder for.
  enum FixtureVideos {
    private static let clip = file("clip.mp4", FixtureClip.data)
    /// The first bytes of a WebM file.
    private static let unplayable = file("clip.webm", Data([0x1A, 0x45, 0xDF, 0xA3]))

    static let parts = VideoParts(
      asset: { AVURLAsset(url: $0.pathExtension == "mp4" ? clip : unplayable) },
      sound: VideoParts.app.sound)

    private static func file(_ name: String, _ data: Data) -> URL {
      let url = URL.temporaryDirectory.appending(path: "fixture-\(name)")
      try? data.write(to: url, options: .atomic)
      return url
    }
  }

  /// The newest posts of the fixture `account-videos`.
  extension FixtureTimeline {
    static let photo = "https://media.example.com/hills.jpg"
    static let videos = [
      video(
        author: 2, minutes: 60, "A clip and a picture.", ["clip.mp4", "hills.jpg"],
        alt: ["The sun crosses the sky", "Hills"]),
      video(author: 3, minutes: 59, "In a format this phone does not know.", ["clip.webm"]),
      video(author: 4, minutes: 58, "Under a cover.", ["covered.mp4"], tags: [["content-warning", "a synthetic one"]]),
    ]

    private static func video(
      author: Int, minutes: Int64, _ text: String, _ names: [String], alt: [String] = [], tags: [Tag] = []
    ) -> Event {
      let entries = names.enumerated().map { index, name in
        Tag(
          ["imeta", "url https://media.example.com/\(name)"]
            + (name.hasSuffix("jpg") ? ["dim 1600x1200"] : ["dim 640x360", "blurhash LsCIq1eqfjf7?df%fQfjozfjfQfQ"])
            + (alt.isEmpty ? [] : ["alt \(alt[index])"]))
      }
      return event(
        author: author, at: start + 39 * 600 + minutes * 60, kind: 1, tags: entries + tags,
        content: ([text] + names.map { "https://media.example.com/\($0)" }).joined(separator: "\n"))
    }
  }
#endif
