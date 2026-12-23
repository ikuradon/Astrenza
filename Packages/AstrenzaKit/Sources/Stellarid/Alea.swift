/// Johannes Baagøe's Alea, as stellarid has it.
struct Alea {
  private var state: SIMD3<Double>
  private var carry = 1.0

  /// `seed`: the UTF-16 units of the text.
  init(seed: [UInt16]) {
    var mash = Mash()
    state = SIMD3(mash.mix([32]), mash.mix([32]), mash.mix([32]))
    for index in state.indices {
      state[index] -= mash.mix(seed)
      if state[index] < 0 { state[index] += 1 }
    }
  }

  /// At least 0 and below 1.
  mutating func next() -> Double {
    let sum = 2_091_639 * state.x + carry * Mash.unit
    carry = sum.rounded(.towardZero)
    state = SIMD3(state.y, state.z, sum - carry)
    return state.z
  }

  /// A whole number (as long as `low` is one) from `low` up to but without `high`.
  mutating func integer(_ low: Double, _ high: Double) -> Double {
    uniform(low, high).rounded(.down)
  }

  mutating func uniform(_ low: Double, _ high: Double) -> Double {
    next() * (high - low) + low
  }

  mutating func choice<Value>(_ values: [Value], weights: [Double]) -> Value {
    values[Self.index(of: next(), weights: weights)]
  }

  /// The place `value` (0 to 1) falls in when the weights share that range.
  static func index(of value: Double, weights: [Double]) -> Int {
    var left = value * weights.reduce(0, +)
    for (index, weight) in weights.enumerated() {
      if left <= weight { return index }
      left -= weight
    }
    return weights.count - 1
  }

  private struct Mash {
    /// 2^-32.
    static let unit = 2.3283064365386963e-10

    private var value = Double(0xEFC8_249D as UInt32)

    mutating func mix(_ units: [UInt16]) -> Double {
      for unit in units {
        value += Double(unit)
        var product = 0.02519603282416938 * value
        value = product.rounded(.down)
        product = (product - value) * value
        value = product.rounded(.down)
        value += (product - value) * 0x1_0000_0000
      }
      return Double(UInt32(truncatingIfNeeded: UInt64(value))) * Self.unit
    }
  }
}
