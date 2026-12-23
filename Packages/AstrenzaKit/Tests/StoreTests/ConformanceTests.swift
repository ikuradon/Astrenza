import StoreConformance
import Testing

@testable import Store

/// The shared store behaviour (decision 0002, harness rules: one conformance suite runs against both stores).
struct GRDBStoreConformanceTests {
  @Test(arguments: StoreConformance.caseNames)
  func conformance(_ name: String) throws {
    var store = try GRDBStore()
    try StoreConformance.run(name, on: &store)
  }

  @Test(arguments: StoreConformance.readStateCaseNames)
  func readStateConformance(_ name: String) throws {
    var store = try GRDBStore()
    try StoreConformance.runReadState(name, on: &store)
  }

  @Test func outboxConformance() throws {
    var store = try GRDBStore()
    try StoreConformance.runOutbox(on: &store)
  }
}
