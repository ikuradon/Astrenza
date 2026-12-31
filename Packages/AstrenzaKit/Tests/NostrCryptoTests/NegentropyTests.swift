import Crypto
import NostrKit
import Testing

@testable import NostrCrypto

/// The comparison of two sets (NIP-77), against the messages of another implementation and against a side that lies.
struct NegentropyTests {
  /// Three in each second, so that bounds need a part of an id.
  static func item(_ index: Int) -> Negentropy.Item {
    guard let id = EventID(bytes: Array(Crypto.SHA256.hash(data: Array("negentropy \(index)".utf8)))) else {
      preconditionFailure("a hash has 32 bytes")
    }
    return .init(createdAt: 1_700_000_000 + Int64(index / 3) * 40, id: id)
  }

  static func ids(_ indices: [Int]) -> [EventID] { indices.map { item($0).id }.sorted() }

  /// What two sides found out who talked until all was said.
  struct Talk {
    /// What the first one lacks, what it has alone, and how many messages it sent.
    var (missing, lacking): ([EventID], [EventID]) = ([], [])
    var sent = 0

    init(_ ours: Negentropy, _ theirs: Negentropy) throws {
      var message: [UInt8]? = ours.opening()
      while let next = message, sent < 50 {
        sent += 1
        let step = try ours.answer(#require(theirs.answer(next, isAnswering: true).reply))
        message = step.reply
        missing = (missing + step.missing).sorted()
        lacking = (lacking + step.lacking).sorted()
      }
    }
  }

  /// The messages nostr-tools writes for the same two sets.
  @Test func itSpeaksAsAnotherImplementationDoes() throws {
    let ours = Negentropy((0..<60).filter { $0 % 20 != 7 }.map { Self.item($0) })
    let theirs = Negentropy((0..<60).filter { $0 != 30 && $0 != 31 }.map { Self.item($0) })
    #expect(Hex.encode(ours.opening()) == Self.opening)
    #expect(try theirs.answer(ours.opening(), isAnswering: true).reply.map(Hex.encode) == Self.theirs)
    let step = try ours.answer(#require(Hex.decode(Self.theirs)))
    #expect(step.reply == nil)
    #expect(step.missing.sorted() == Self.ids([7, 27, 47]) && step.lacking.sorted() == Self.ids([30, 31]))
  }

  /// Nearly all of a day is known: some hundred bytes say so. A short frame needs more messages, for the same result.
  @Test func aDayThatIsKnownTakesLittle() throws {
    let ours = Negentropy((0..<3000).filter { $0 % 1000 != 7 }.map { Self.item($0) })
    let theirs = Negentropy((0..<3000).filter { $0 != 2 }.map { Self.item($0) })
    let known = try Talk(ours, theirs)
    #expect(known.missing == Self.ids([7, 1007, 2007]) && known.lacking == Self.ids([2]) && known.sent == 2)
    #expect(try Talk(ours, ours).sent == 1)
    #expect(try Talk(Negentropy([]), theirs).missing.count == 2999)

    let half = (0..<3000).filter { $0 % 2 == 0 }
    let short = Negentropy(half.map { Self.item($0) }, frameLimit: 4096)
    let result = try Talk(short, theirs)
    #expect(result.missing == Self.ids((0..<3000).filter { $0 % 2 == 1 }) && result.lacking == Self.ids([2]))
    #expect(short.opening().count < 4096 && result.sent > 3)
  }

  /// Cut short anywhere, and with lengths and times that lie.
  @Test func nonsenseIsToldFromAnAnswer() throws {
    let ours = Negentropy((0..<100).map { Self.item($0) })
    let whole = try #require(Hex.decode(Self.theirs))
    for count in [0, 1, 6, 7, 40, whole.count - 1] where count != 1 {
      #expect(throws: Negentropy.Nonsense.self) { try ours.answer(Array(whole.prefix(count))) }
    }
    let endless = [UInt8](repeating: 0xFF, count: 20)
    for message: [UInt8] in [
      // Another version, a mode nobody knows, more ids than there are bytes, a bound longer than an id, a number
      // without an end.
      [0x62], [0x61, 0, 0, 3], [0x61, 0, 0, 2, 0xFF, 0xFF, 0x7F], [0x61, 0, 33, 0], [0x61] + endless,
    ] {
      #expect(throws: Negentropy.Nonsense.self) { try ours.answer(message) }
    }
    // Times beyond every number, and a bound behind the end: the ranges are empty, and nothing is said of them.
    let far: [UInt8] = [0x81] + [UInt8](repeating: 0xFF, count: 8) + [0x7F]
    let step = try ours.answer([0x61] + far + [0, 0] + far + [1, 9, 2, 0] + [0, 1, 7, 1] + endless[..<16])
    #expect(step.missing.isEmpty && step.lacking.isEmpty)
  }

  static let opening = """
    6186aacfe229010801072471eab5e2988a7160862dbf5825fc510001a8e308c40773127c6f5ac7647676344029014f01d0fc\
    5325ffad72fb3f02a8effae272c72901e001ed097de42d2f94fa553997a4f9ad8223510001a449a25ace262482d8dce4d24f\
    1c45752901d5016b326bc8b55afdc57aee6d368b28b77851000126af596873c79a6b2d3610be3d872b9c2901a20132595223\
    3c74baaa5d9c17a9872f62962901ce0141b969cb46ad0a7043255e1f32b8a0482901ed01a19ad0bc3bac4b483fe435bab3db\
    13742901f801309430bbeedf5d1f43571467a891c22b51000134b14ee0b6954e004ccc71fa498461ea290001390699cf0f87\
    eb39292e9d100baa51b12900017d4ba21dcc8f530d42354bc4958b41fa290001c96af8dabd65774fffe604d742558f3f0000\
    01b654b9d4cd9e59ebd1877c54a902eef8
    """

  static let theirs = """
    6186aacfe22901080051000205081706e2c9021ad26ed230211ac3280ffa3177102e8ae1bc562dc5a05ed6b74bc495ef12cd\
    b3845af00d6483a7b13d318fde2c2ee88874f4d2f60491ec1cb8bdae771e83b25226cfc602c9df73d556a71e9bce4a83c991\
    d9235d5110066995bac53406baaedb65dc9cf5427e2866e45421326f4d390cad9a2efdca2d9d30b060f900339502e3e1d210\
    36f8ba90a03092b12d61bd00f8042c1a084ac73d585700814901d50051000205d5d43301a6604e2b1c618443a28ccfedc5e3\
    da7f67a3c60107e93d9e4d7ac391f361db3799c1d6e92143bf49077d72afe12cc9b5c409ba6ca518a5356acde516037f8de8\
    65c869d0f4ebd8212ad1de59e4a39548919114f80f21961f53516a4d87af6d67751fc3e01697d39440e41649e8d456feae6e\
    2db26ec29b51c7ea3e0ed5233e2889d62c7a70bc88030f367727e4e53fcf3545e48581f64e7e1c378e602901a20202d9b686\
    271b726a20d14edcd03ac951e4b18066e0f0d9834017c3ccd6a2548c0d1f3493486d57ee339785f3b27031b5fc7d8efe837c\
    7adafe7888f3357dfac4fb7901f80051000204f8e7241e76b06a4e6d874a2912cbb043006e7f8a97ffb48bb0577c896ce094\
    f355dd38d347308ebda09d14035e9f76af17526a37e8adff8565dcc71876a85f9fa92ee3d5523d40e4f29a0e1364ec93a2ea\
    42ebf60d8bf3ac99c87cacd3840dbac838b45001c02721d11f1ae1a7e5d1b330dc1d3c2fc3a106f132f5af91f2d2de
    """
}
