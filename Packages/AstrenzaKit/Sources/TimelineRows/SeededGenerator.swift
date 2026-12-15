/// Deterministic random number generator (SplitMix64). All randomness in the spike comes from it,
/// so a seed reproduces a run exactly. Failure messages always include `seed`.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
  /// The seed this generator (or the stream it was forked from) started with.
  public let seed: UInt64
  private var state: UInt64

  public init(seed: UInt64) {
    self.seed = seed
    self.state = seed
  }

  public mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  /// An independent stream derived from this seed and a salt. Forking does not advance `self`,
  /// so adding a new consumer of randomness does not change the values other consumers see.
  public func fork(_ salt: UInt64) -> SeededGenerator {
    var mixer = SeededGenerator(seed: seed ^ (salt &* 0xD6E8_FEB8_6659_FD93))
    return SeededGenerator(seed: mixer.next())
  }

  /// A uniformly distributed value in `0 ..< 1`.
  public mutating func unit() -> Double {
    Double(next() >> 11) * 0x1.0p-53
  }

  /// A uniformly distributed value in `range`.
  public mutating func double(in range: ClosedRange<Double>) -> Double {
    range.lowerBound + unit() * (range.upperBound - range.lowerBound)
  }

  /// A uniformly distributed integer in `range`.
  public mutating func int(in range: ClosedRange<Int>) -> Int {
    Int.random(in: range, using: &self)
  }

  /// `true` with the given probability.
  public mutating func chance(_ probability: Double) -> Bool {
    unit() < probability
  }

  /// A uniformly chosen element of a non-empty array.
  public mutating func pick<Element>(_ elements: [Element]) -> Element {
    precondition(!elements.isEmpty, "pick from an empty array (seed \(seed))")
    return elements[int(in: 0...(elements.count - 1))]
  }
}
