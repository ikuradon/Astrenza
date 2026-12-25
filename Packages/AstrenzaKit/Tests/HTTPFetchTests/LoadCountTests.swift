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
    let answer = Data("HTTP/1.1 200 OK\r\nContent-Length: 5000\r\nConnection: close\r\n\r\n".utf8) + Data(count: 5000)
    let (requests, asked) = AsyncStream<Int>.makeStream()
    let listener = try NWListener(using: .tcp, on: .any)
    defer { listener.cancel() }
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { request, _, _, _ in
        asked.yield(request?.count ?? 0)
        connection.send(content: answer, isComplete: true, completion: .contentProcessed { _ in })
      }
    }
    let (ports, ready) = AsyncStream<NWEndpoint.Port>.makeStream()
    listener.stateUpdateHandler = { if case .ready = $0, let port = listener.port { ready.yield(port) } }
    listener.start(queue: .global())
    let port = try #require(await ports.first { _ in true })

    let meter = DataUseMeter()
    let session = URLSession(
      configuration: .ephemeral, delegate: RedirectRefusal(meter: meter.of(.pictures)), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    _ = try await session.data(from: try #require(URL(string: "http://127.0.0.1:\(port)/picture")))
    var counted = meter.take()
    while counted.isEmpty {
      await Task.yield()
      counted = meter.take()
    }
    let count = try #require(counted[DataUseKey(.pictures, .wifi)])
    #expect(count.down == Int64(answer.count))
    #expect(count.up == (await requests.first { _ in true }).map(Int64.init))
  }
}
