import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Testing
import zlib

@testable import RelayPool

/// What the pool counts of its relays (docs/spec.md, "Data use").
@Suite(.hangCap)
struct PoolDataUseTests {
  typealias Fixtures = PoolFixtures

  @Test func aRelayIsCountedByWhatItSentAndHowMuchOfItWasNew() async throws {
    let meter = DataUseMeter()
    let bed = PoolTestBed(meter: meter)
    let first = await bed.open(Fixtures.relayA)
    let second = await bed.open(Fixtures.relayB)
    await bed.pool.submit(Fixtures.stream("one"), to: first)
    await bed.pool.submit(Fixtures.stream("two"), to: second)
    await bed.pool.drain()
    let sockets = bed.transport.connections
    let old = Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1))
    let new = Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note2))
    await sockets[0].deliver(text: old)
    await bed.pool.drain()
    // The same post from another relay, on mobile data by now, and one more.
    meter.setNetwork(.mobile)
    await sockets[1].deliver(text: old)
    await sockets[1].deliver(text: new)
    await sockets[1].deliver(.closed(code: 1006))
    await bed.pool.drain()

    let counts = meter.take()
    let wifi = try #require(counts[DataUseKey(.relay(Fixtures.relayA), .wifi)])
    #expect(wifi.down == Int64(old.utf8.count))
    #expect(wifi.up == bed.transport.sentTexts.first.map { Int64($0.utf8.count) })
    #expect([wifi.events, wifi.newEvents, wifi.connections, wifi.failures] == [1, 1, 1, 0])
    #expect(wifi.purposes == .own)
    #expect(counts[DataUseKey(.relay(Fixtures.relayA), .mobile)] == nil)
    let mobile = try #require(counts[DataUseKey(.relay(Fixtures.relayB), .mobile)])
    #expect(mobile.down == Int64(old.utf8.count + new.utf8.count))
    #expect([mobile.events, mobile.newEvents, mobile.connections, mobile.failures] == [2, 1, 0, 1])
    #expect(meter.take().isEmpty)
  }

  /// A relay that compresses counts by what goes over the network, about: its posts as its zlib packs them, one after the
  /// other or each alone, as it said. Only the first hundred are packed again here, the others count like those.
  @Test(arguments: ["permessage-deflate", "permessage-deflate; server_no_context_takeover"])
  func aRelayThatCompressesCountsCompressed(answer: String) async throws {
    let meter = DataUseMeter()
    let bed = PoolTestBed(meter: meter)
    let key = await bed.open(Fixtures.relayA, opened: false)
    let socket = try #require(bed.transport.latest)
    socket.compress(answer)
    await socket.deliver(.opened)
    await bed.pool.submit(Fixtures.stream("one"), to: key)
    var random = SeededRandom(seed: 7)
    let words = "a the of posts are made up so long and here to be read by nobody at all".split(separator: " ")
    let posts = (0..<400).map { index in
      let text = (0..<Int.random(in: 4...40, using: &random)).map { _ in words.randomElement(using: &random) ?? "" }
      let post = Fixtures.author.sign(createdAt: Int64(index), kind: 1, content: text.joined(separator: " "))
      return Fixtures.frame(.event(subscriptionID: "rc-s1", event: post))
    }
    for post in posts { await socket.deliver(text: post) }
    let counted = try #require(meter.take()[DataUseKey(.relay(Fixtures.relayA), .wifi)]).down
    let text = posts.reduce(0) { $0 + $1.utf8.count }
    // All of them, packed as the relay does.
    let alone = answer.contains("server_no_context_takeover")
    let packed = Self.packed(posts, alone: alone)
    #expect(packed < text * 3 / 4)
    #expect(abs(Double(counted) / Double(packed) - 1) < 0.1, "\(counted) for \(packed) of \(text)")
  }

  /// The size of the messages as a relay's zlib packs them (RFC 7692).
  private static func packed(_ messages: [String], alone: Bool) -> Int {
    var stream = z_stream()
    let size = Int32(MemoryLayout<z_stream>.size)
    deflateInit2_(&stream, 6, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, size)
    defer { deflateEnd(&stream) }
    var output = [UInt8](repeating: 0, count: 1 << 20)
    return messages.reduce(0) { all, message in
      if alone { deflateReset(&stream) }
      let before = stream.total_out
      var input = Array(message.utf8)
      input.withUnsafeMutableBufferPointer { input in
        output.withUnsafeMutableBufferPointer { output in
          (stream.next_in, stream.avail_in) = (input.baseAddress, uInt(input.count))
          (stream.next_out, stream.avail_out) = (output.baseAddress, uInt(output.count))
          deflate(&stream, Z_SYNC_FLUSH)
        }
      }
      return all + Int(stream.total_out - before) - 4
    }
  }

  /// By what it was asked and sent, not by the role its connection was opened with.
  @Test func aRelayIsForWhatItWasAsked() async {
    let meter = DataUseMeter()
    let bed = PoolTestBed(meter: meter)
    let other = await bed.open(Fixtures.relayC, role: .discovery)
    func purposes(_ asked: Filter...) async -> RelayPurposes? {
      _ = meter.take()
      for (index, filter) in asked.enumerated() {
        await bed.pool.submit(Fixtures.fetch("\(index)-\(filter)", filter), to: other)
      }
      return meter.take().first?.value.purposes
    }
    let author = Fixtures.author.publicKey
    #expect(await purposes(Filter(authors: [author], kinds: [0, 3, 10_002])) == .lookups)
    #expect(await purposes(Fixtures.notes) == .people)
    #expect(await purposes(Filter(kinds: [1], search: "synthetic")) == .search)
    #expect(
      await purposes(Filter(kinds: [1059], tagValues: ["p": [author.hex]]), Fixtures.notes) == [.messages, .people])
    await bed.pool.setOwnRelays([Fixtures.relayC], for: Fixtures.account.publicKey)
    #expect(await purposes(Fixtures.notes) == .own)
  }
}
