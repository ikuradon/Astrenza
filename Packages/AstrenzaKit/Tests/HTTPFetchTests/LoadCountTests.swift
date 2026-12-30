import Foundation
import Network
import RelayCore
import Synchronization
import Testing

@testable import HTTPFetch

/// What a load takes is counted by what went over the line, heads included (docs/spec.md, "Data use"). A stubbed
/// protocol says nothing of that, and the loader asks no local host, so its session's delegate is asked here, about a
/// server on this machine.
@Suite(.hangCap)
struct LoadCountTests {
  @Test func aLoadCountsWhatWentOverTheLine() async throws {
    let (requests, asked) = AsyncStream<Int>.makeStream()
    let (listener, url) = try await Self.server(readingAtLeast: 1) { asked.yield($0) }
    defer { listener.cancel() }
    let meter = DataUseMeter()
    let session = Self.session(meter)
    defer { session.invalidateAndCancel() }
    _ = try await session.data(from: url)
    let count = try await Self.count(meter)
    #expect(count.down == Int64(Self.answer.count))
    #expect(count.up == (await requests.first { _ in true }).map(Int64.init))
  }

  /// Whoever waits for an upload hears how much of it went up, and it is counted like every other load.
  @Test func anUploadTellsHowMuchWentUp() async throws {
    let picture = Data(count: 200_000)
    let (listener, url) = try await Self.server(readingAtLeast: picture.count) { _ in }
    defer { listener.cancel() }
    let meter = DataUseMeter()
    let session = Self.session(meter)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    (request.httpMethod, request.httpBody) = ("PUT", picture)
    let told = Mutex<[Double]>([])
    let refusal = try #require(session.delegate as? RedirectRefusal)
    let sending = SentBody({ part in told.withLock { $0.append(part) } }, refusal: refusal)
    _ = try await session.bytes(for: request, delegate: sending).0.reduce(into: 0) { count, _ in count += 1 }
    #expect(try await Self.count(meter).up > Int64(picture.count))
    let parts = told.withLock { $0 }
    #expect(parts.last == 1 && parts == parts.sorted(), "\(parts)")
  }

  // MARK: The server

  private static let answer =
    Data("HTTP/1.1 200 OK\r\nContent-Length: 5000\r\nConnection: close\r\n\r\n".utf8) + Data(count: 5000)

  /// Answers one request once it read that much of it.
  private static func server(
    readingAtLeast count: Int, asked: @escaping @Sendable (Int) -> Void
  ) async throws -> (NWListener, URL) {
    let listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: count, maximumLength: 1 << 20) { request, _, _, _ in
        asked(request?.count ?? 0)
        connection.send(content: answer, isComplete: true, completion: .contentProcessed { _ in })
      }
    }
    let (ports, ready) = AsyncStream<NWEndpoint.Port>.makeStream()
    listener.stateUpdateHandler = { if case .ready = $0, let port = listener.port { ready.yield(port) } }
    listener.start(queue: .global())
    let port = try #require(await ports.first { _ in true })
    return (listener, try #require(URL(string: "http://127.0.0.1:\(port)/picture")))
  }

  private static func session(_ meter: DataUseMeter) -> URLSession {
    URLSession(configuration: .ephemeral, delegate: RedirectRefusal(meter: meter.of(.pictures)), delegateQueue: nil)
  }

  private static func count(_ meter: DataUseMeter) async throws -> DataUseCount {
    var counted = meter.take()
    while counted.isEmpty {
      await Task.yield()
      counted = meter.take()
    }
    return try #require(counted[DataUseKey(.pictures, .wifi)])
  }
}
