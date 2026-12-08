import RelayCore

// Relay URLs as literals in the tests.
extension RelayURL: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) {
    self.init(value)
  }
}
