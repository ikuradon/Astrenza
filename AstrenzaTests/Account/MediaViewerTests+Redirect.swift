import AVFoundation
import Foundation
import Testing

@testable import Astrenza

extension MediaViewerTests {
  /// Media servers keep the files elsewhere: the post names one host, and that redirects to another.
  @Test func aVideoPlaysThatItsServerRedirectsToAnotherHost() async throws {
    let clip = try #require(URL(string: "https://media.example.com/a.mp4"))
    let server = try Server(Data(contentsOf: await FixtureVideos.parts.asset(clip).url))
    defer { server.stop() }
    let port = try #require(await server.start())
    let moved = try #require(URL(string: "http://127.0.0.1:\(port)/moved.mp4"))
    #expect(try await VideoParts.app.asset(moved).load(.isPlayable))
  }
}
