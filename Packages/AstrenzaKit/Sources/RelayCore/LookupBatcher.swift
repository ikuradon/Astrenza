/// Names a request a caller submits to a relay; one request may go out as several REQs (chunks).
public struct RequestID: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let raw: String
  public init(_ raw: String) { self.raw = raw }
  public static func < (lhs: RequestID, rhs: RequestID) -> Bool { lhs.raw < rhs.raw }
  public var description: String { raw }
}
