import AVFoundation
import Foundation
import HomeTimeline
import Network
import Synchronization
import Testing

@testable import Astrenza

/// What a video took is counted by the player's own log (docs/spec.md, "Data use"), which knows only of a load over a
/// network: here the clip comes from a server on this device.
extension MediaViewerTests {
  /// Sends one file a little at a time, so that a video is left while its load runs. Asked for `/moved.mp4` it redirects
  /// to another host, which is itself under its other name.
  final class Server: Sendable {
    private static let step = 32_768
    /// The answers still being sent.
    let answers = Mutex(0)
    private let file: Data
    private let listener: NWListener

    init(_ file: Data) throws {
      self.file = file
      listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async -> NWEndpoint.Port? {
      let (ports, ready) = AsyncStream<NWEndpoint.Port>.makeStream()
      listener.stateUpdateHandler = { [listener] in
        if case .ready = $0, let port = listener.port { ready.yield(port) }
      }
      listener.newConnectionHandler = { connection in
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { request, _, _, _ in
          let request = String(bytes: request ?? Data(), encoding: .utf8) ?? ""
          Task { await self.answer(request, on: connection) }
        }
      }
      listener.start(queue: .global())
      return await ports.first { _ in true }
    }

    func stop() { listener.cancel() }

    private func answer(_ request: String, on connection: NWConnection) async {
      answers.withLock { $0 += 1 }
      defer {
        answers.withLock { $0 -= 1 }
        connection.cancel()
      }
      if request.contains(" /moved.mp4 "), let port = listener.port {
        let address = "http://localhost:\(port)/a.mp4"
        let head = "HTTP/1.1 302 Found\r\nLocation: \(address)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        _ = await send(Data(head.utf8), on: connection)
        return
      }
      var (first, last) = (0, file.count - 1)
      if let range = request.firstMatch(of: /[Rr]ange: bytes=(\d+)-(\d*)/) {
        (first, last) = (Int(range.1) ?? 0, min(Int(range.2) ?? last, last))
      }
      guard first <= last else { return }
      let head = """
        HTTP/1.1 206 Partial Content\r
        Content-Type: video/mp4\r
        Accept-Ranges: bytes\r
        Content-Range: bytes \(first)-\(last)/\(file.count)\r
        Content-Length: \(last - first + 1)\r
        Connection: close\r
        \r

        """
      guard await send(Data(head.utf8), on: connection) else { return }
      while first <= last {
        let part = file[first...min(last, first + Self.step - 1)]
        guard await send(part, on: connection) else { return }
        first += part.count
        try? await Task.sleep(for: .milliseconds(20))
      }
    }

    private func send(_ data: Data, on connection: NWConnection) async -> Bool {
      await withCheckedContinuation { done in
        connection.send(content: data, completion: .contentProcessed { done.resume(returning: $0 == nil) })
      }
    }
  }

  /// The viewer pages from one video to the next and is closed over that one, each while it still loads. The player goes
  /// on loading as long as the last frame stays, and that counts too.
  @Test func aVideoCountsAlsoWhatCameWhileItWasLeft() async throws {
    // Long enough to load for seconds: what follows the clip is nothing to play.
    let address = try #require(URL(string: "https://media.example.com/a.mp4"))
    let clip = try Data(contentsOf: await FixtureVideos.parts.asset(address).url)
    let file = clip + Data([0x00, 0x80, 0x00, 0x00]) + Data("free".utf8) + Data(count: 0x80_0000 - 8)
    let server = try Server(file)
    defer { server.stop() }
    let port = try #require(await server.start())
    let counted = Mutex<Int64>(0)
    let parts = VideoParts(
      asset: { AVURLAsset(url: URL(string: "http://127.0.0.1:\(port)/\($0.lastPathComponent)") ?? $0) },
      sound: { _, done in done() }, loaded: { bytes in counted.withLock { $0 += bytes } })

    let viewer = MediaViewerPresenter(videos: parts)
    viewer.open(try #require(MediaViewerItem(media: Self.media("a.mp4", "b.mp4"), tapped: 0)))
    let first = try await playing(viewer)
    viewer.page(by: 1)
    try #require(viewer.playback).start()
    let second = try await playing(viewer)
    let before = await first.loaded + second.loaded
    viewer.leave()
    viewer.close()
    await eventually { server.answers.withLock { $0 } == 0 }
    await eventually {
      try? await Task.sleep(for: .milliseconds(100))
      let all = await first.loaded + second.loaded
      return counted.withLock { $0 } == all
    }
    #expect(counted.withLock { $0 } > before)
  }

  /// A video that plays. Without its player the log would be gone.
  private struct Shown {
    let player: AVPlayer
    let item: AVPlayerItem

    /// What the player says that it got.
    @MainActor var loaded: Int64 {
      get async { await item.accessLog?.events.reduce(0) { $0 + $1.numberOfBytesTransferred } ?? 0 }
    }
  }

  private func playing(_ viewer: MediaViewerPresenter) async throws -> Shown {
    let playback = try #require(viewer.playback)
    await eventually { playback.time > 0 }
    let player = try #require(playback.player)
    return Shown(player: player, item: try #require(player.currentItem))
  }
}
