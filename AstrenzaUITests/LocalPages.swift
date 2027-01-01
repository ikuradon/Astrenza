import Foundation
import Network
import XCTest

/// A web server inside the test, which only this device reaches, with two pages: the whole of the first is a link to the
/// second. A page over the app loads like that with and without a network.
final class LocalPages: Sendable {
  private let listener: NWListener

  init() throws {
    let here = NWParameters.tcp
    here.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: here)
  }

  /// The address of the first page, once the server listens.
  @MainActor
  func start() throws -> String {
    let isReady = XCTestExpectation(description: "the server listens")
    listener.stateUpdateHandler = { if case .ready = $0 { isReady.fulfill() } }
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { request, _, _, _ in
        let request = String(bytes: request ?? Data(), encoding: .utf8) ?? ""
        connection.send(
          content: Self.answer(to: request), isComplete: true,
          completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    listener.start(queue: .global())
    XCTAssertEqual(XCTWaiter.wait(for: [isReady], timeout: 10), .completed)
    return "http://127.0.0.1:\(try XCTUnwrap(listener.port))/first"
  }

  func stop() { listener.cancel() }

  private static func answer(to request: String) -> Data {
    let isSecond = request.hasPrefix("GET /second ")
    let content = isSecond ? "<p>The second page</p>" : "<a href='/second'>The first page</a>"
    let page = """
      <!DOCTYPE html><meta name="viewport" content="width=device-width"><meta name="color-scheme" content="light dark">
      <title>A page</title><style>a, p { position: fixed; inset: 0; margin: 0; padding: 40vh 20px; font-size: 32px }</style>
      \(content)
      """
    let head = """
      HTTP/1.1 200 OK\r
      Content-Type: text/html; charset=utf-8\r
      Content-Length: \(page.utf8.count)\r
      Connection: close\r
      \r

      """
    return Data((head + page).utf8)
  }
}
