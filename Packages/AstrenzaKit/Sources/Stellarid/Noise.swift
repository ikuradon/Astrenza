/// simplex-noise's three-dimensional noise, and what stellarid makes of it.
struct Noise {
  private static let gradients: [SIMD3<Double>] = [
    [1, 1, 0], [-1, 1, 0], [1, -1, 0], [-1, -1, 0], [1, 0, 1], [-1, 0, 1],
    [1, 0, -1], [-1, 0, -1], [0, 1, 1], [0, -1, 1], [0, 1, -1], [0, -1, -1],
  ]
  private static let sixth = 1.0 / 6.0

  private let table: [Int]

  init(seed: Double) {
    var random = Alea(seed: Array(Self.written(seed).utf16))
    var table = Array(0..<256)
    for index in 0..<255 {
      table.swapAt(index, index + Int(random.next() * Double(256 - index)))
    }
    self.table = table + table
  }

  /// As JavaScript writes a number of at least 0 and below 1: the digits are Swift's, an exponent comes later and
  /// without a leading zero.
  static func written(_ number: Double) -> String {
    if number == 0 { return "0" }
    let text = "\(number)"
    guard let mark = text.firstIndex(of: "e"), let exponent = Int(text[mark...].dropFirst()) else { return text }
    guard exponent >= -6 else { return "\(text[..<mark].replacing(".0", with: ""))e\(exponent)" }
    let digits = text[..<mark].replacing(".0", with: "").replacing(".", with: "")
    return "0." + String(repeating: "0", count: -exponent - 1) + digits
  }

  /// -1 to 1.
  func value(_ x: Double, _ y: Double, _ depth: Double) -> Double {
    let skew = (x + y + depth) * (1.0 / 3.0)
    let point = SIMD3(x, y, depth)
    let cell = (point + skew).rounded(.down)
    let unskew = (cell.x + cell.y + cell.z) * Self.sixth
    let near = point - (cell - unskew)
    let (second, third) = Self.corners(near)
    // Number by number: the conversions of whole vectors are many times slower.
    let place = SIMD3(Int(cell.x), Int(cell.y), Int(cell.z)) & 255

    func corner(_ step: SIMD3<Int>, _ shift: Double) -> Double {
      let way = near - SIMD3(Double(step.x), Double(step.y), Double(step.z)) + shift
      var reach = 0.6 - way.x * way.x - way.y * way.y - way.z * way.z
      guard reach >= 0 else { return 0 }
      let hash = table[place.y + step.y + table[place.z + step.z]]
      let gradient = Self.gradients[table[place.x + step.x + hash] % 12]
      reach *= reach
      return reach * reach * (gradient.x * way.x + gradient.y * way.y + gradient.z * way.z)
    }
    return 32
      * (corner([0, 0, 0], 0) + corner(second, Self.sixth) + corner(third, 2 * Self.sixth)
        + corner([1, 1, 1], 3 * Self.sixth))
  }

  /// The second and third corner of the tetrahedron the point is in: the way there takes the largest side first.
  private static func corners(_ near: SIMD3<Double>) -> (second: SIMD3<Int>, third: SIMD3<Int>) {
    if near.x >= near.y {
      if near.y >= near.z { return ([1, 0, 0], [1, 1, 0]) }
      return near.x >= near.z ? ([1, 0, 0], [1, 0, 1]) : ([0, 0, 1], [1, 0, 1])
    }
    if near.y < near.z { return ([0, 0, 1], [0, 1, 1]) }
    return near.x < near.z ? ([0, 1, 0], [0, 1, 1]) : ([0, 1, 0], [1, 1, 0])
  }

  /// Six octaves of `octave`, each half as strong as the one before and twice as fine.
  private func octaves(_ x: Double, _ y: Double, _ depth: Double, _ octave: (Double) -> Double) -> Double {
    var sum = 0.0
    var strengths = 0.0
    var strength = 1.0
    var scale = 1.0
    for _ in 0..<6 {
      sum += strength * octave(value(x * scale, y * scale, depth * scale))
      strengths += strength
      strength *= 0.5
      scale *= 2
    }
    return sum / strengths
  }

  func simplex(_ x: Double, _ y: Double, _ depth: Double) -> Double {
    octaves(x, y, depth) { $0 * 0.5 + 0.5 }
  }

  func ridged(_ x: Double, _ y: Double, _ depth: Double) -> Double {
    1 - octaves(x, y, depth) { abs($0) }
  }

  func domainWarping(_ x: Double, _ y: Double, _ depth: Double) -> Double {
    let shift = value(x, y, depth) * 0.5 + 0.5
    return simplex(x + shift, y + shift, depth + shift)
  }
}
