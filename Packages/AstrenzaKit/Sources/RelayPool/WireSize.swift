import RelayCore
import zlib

/// How the messages of one connection are compressed, as the relay agreed when it opened (RFC 7692). iOS asks every
/// relay for it, and compresses what it sends itself where the relay agreed.
public struct MessageCompression: Hashable, Sendable {
  /// The relay compresses each message alone. Else a message refers to the ones before it, which makes it smaller.
  let relayStartsAnew: Bool
  let appStartsAnew: Bool

  /// `answer`: the extensions the relay named in its answer to the upgrade; nil when compression is not among them.
  public init?(answer: String?) {
    let names = (answer ?? "").lowercased().split { ";,= ".contains($0) }
    guard names.contains("permessage-deflate") else { return nil }
    relayStartsAnew = names.contains("server_no_context_takeover")
    appStartsAnew = names.contains("client_no_context_takeover")
  }
}

/// How much the messages of one connection come to on the network, in both directions. iOS tells the size of a message
/// only once it is unpacked, so this packs it again as its sender did (docs/spec.md, "Data use").
struct WireSizes {
  var down: WireSize
  var up: WireSize

  init(_ compression: MessageCompression) {
    down = WireSize(startsAnew: compression.relayStartsAnew)
    up = WireSize(startsAnew: compression.appStartsAnew)
  }
}

/// Packs the first messages and counts the rest by what those came to: packing all would take power for a number.
struct WireSize {
  static let packed = 100

  private let startsAnew: Bool
  private var packer: Packer?
  private var seen = 0
  private var text: Int64 = 0
  private var wire: Int64 = 0

  init(startsAnew: Bool) { self.startsAnew = startsAnew }

  mutating func size(of message: [UInt8]) -> Int64 {
    let length = Int64(message.count)
    guard seen < Self.packed else { return text > 0 ? length * wire / text : length }
    seen += 1
    guard let packer = packer ?? Packer() else { return length }
    // It holds a quarter of a megabyte: no longer than it is needed.
    self.packer = seen < Self.packed ? packer : nil
    let size = packer.size(of: message, startsAnew: startsAnew)
    text += length
    wire += size
    return size
  }
}

/// The system's zlib, as a WebSocket packs its messages. Sendable because a slot of the pool that holds one is: only the
/// pool packs with it, one message after the other.
private final class Packer: @unchecked Sendable {
  private var stream = z_stream()

  init?() {
    let isReady =
      deflateInit2_(
        &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)) == Z_OK
    guard isReady else { return nil }
  }

  deinit { deflateEnd(&stream) }

  func size(of message: [UInt8], startsAnew: Bool) -> Int64 {
    if startsAnew { deflateReset(&stream) }
    let before = startsAnew ? 0 : stream.total_out
    var message = message
    var output = [UInt8](repeating: 0, count: 16_384)
    message.withUnsafeMutableBufferPointer { input in
      output.withUnsafeMutableBufferPointer { output in
        stream.next_in = input.baseAddress
        stream.avail_in = uInt(input.count)
        repeat {
          stream.next_out = output.baseAddress
          stream.avail_out = uInt(output.count)
          deflate(&stream, Z_SYNC_FLUSH)
        } while stream.avail_out == 0
      }
    }
    // The last four bytes of a flush are not sent.
    return max(0, Int64(stream.total_out - before) - 4)
  }
}
