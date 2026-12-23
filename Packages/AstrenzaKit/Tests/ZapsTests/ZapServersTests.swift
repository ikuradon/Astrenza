import Foundation
import HTTPFetch
import NostrCrypto
import NostrKit
import NostrTestSupport
import SyncCore
import Synchronization
import Testing

@testable import ZapCore
@testable import Zaps

/// An address server at `*.example.com`. No network.
private final class FakeAddressServer: URLProtocol, @unchecked Sendable {
  static let provider = TestSigner(label: "zap-provider")
  static let changes = Mutex<@Sendable (inout Bolt11.MadeUp) -> Void>({ _ in })

  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host?.hasSuffix(".example.com") == true
  }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url else { return }
    let body = Self.answer(to: url)
    let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)
    if let response { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
    client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  private static func answer(to url: URL) -> String? {
    switch url.path() {
    case "/.well-known/lnurlp/zoe":
      return """
        {"tag":"payRequest","callback":"https://pay.example.com/zap","minSendable":1000,"maxSendable":100000000,
        "metadata":"[]","allowsNostr":true,"nostrPubkey":"\(provider.publicKey.hex)"}
        """
    case "/zap":
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
      var invoice = Bolt11.MadeUp(
        millisatoshis: Int64(value("amount")) ?? 0, createdAt: 1_700_000_000, description: value("nostr"),
        preimage: String(repeating: "1", count: 64))
      changes.withLock { $0(&invoice) }
      return #"{"pr":"\#(invoice.text)","routes":[],"verify":"https://pay.example.com/verify"}"#
    case "/verify": return #"{"status":"OK","settled":true,"preimage":"\#(String(repeating: "1", count: 64))"}"#
    default: return nil
    }
  }
}

private struct PublicResolver: HostResolving {
  func addresses(of host: String) async throws -> [HostAddress] { [.v4([203, 0, 113, 10])] }
}

@Suite(.serialized, .timeLimit(.minutes(20)))
struct ZapServersTests {
  private let servers = ZapServers(
    loader: PublicHTTPSLoader(
      userAgent: "test", timeout: 20, protocolClasses: [FakeAddressServer.self], resolver: PublicResolver()))
  private let request = TestSigner(label: "zap-sender").sign(
    createdAt: 1_700_000_000, kind: 9_734, content: "well said + more")

  @Test func getsACheckedInvoiceFromAnAddress() async throws {
    let address = try #require(LightningAddress("zoe@www.example.com"))
    let service = try await servers.service(of: address)
    #expect(service.receiptKey == FakeAddressServer.provider.publicKey)
    let invoice = try await servers.invoice(for: request, amount: 21_000, from: service, of: address) { 1_700_000_000 }
    #expect(invoice.bolt11.amount == 21_000)
    #expect(await servers.provesPaid(invoice.bolt11.paymentHash, at: try #require(invoice.verify)))
    #expect(await !servers.provesPaid(String(repeating: "a", count: 64), at: try #require(invoice.verify)))
    // A server that asks for more than was chosen.
    FakeAddressServer.changes.withLock { $0 = { $0.prefix = "lnbc21u" } }
    defer { FakeAddressServer.changes.withLock { $0 = { _ in } } }
    await #expect(throws: ZapServerFailure.invoice(.wrongAmount)) {
      try await servers.invoice(for: request, amount: 21_000, from: service, of: address) { 1_700_000_000 }
    }
  }

  @Test func saysThatNobodyIsThere() async throws {
    let nobody = try #require(LightningAddress("eve@www.example.com"))
    await #expect(throws: ZapServerFailure.service(.refused(nil))) { try await servers.service(of: nobody) }
  }
}
