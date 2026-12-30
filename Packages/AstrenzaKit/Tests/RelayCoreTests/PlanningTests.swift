import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// Throwaway identities for RelayCore tests (R12).
enum TestKeys {
  static let signers = (0..<300).map { TestSigner(label: "relaycore-author-\($0)") }
  static func author(_ index: Int) -> PublicKey { signers[index].publicKey }
  static func noteID(_ index: Int) -> EventID {
    signers[0].sign(createdAt: Int64(1_700_000_000 + index), kind: 1, content: "note \(index)").id
  }
}

struct PlanningTests {
  static let open = EffectiveLimits(information: RelayInformation(), learned: LearnedLimits())

  struct RejectCase: CustomTestStringConvertible, Sendable {
    let name: String
    let filters: [Filter]
    let operation: RequestOperation
    let error: PlanningError
    var testDescription: String { name }
  }

  static let rejectCases: [RejectCase] = [
    RejectCase(name: "no filters", filters: [], operation: .req, error: .noFilters),
    RejectCase(
      name: "no kinds", filters: [Filter(authors: [TestKeys.author(0)])], operation: .req, error: .filterWithoutKinds),
    RejectCase(name: "empty kinds", filters: [Filter(kinds: [])], operation: .req, error: .filterWithoutKinds),
    RejectCase(
      name: "one filter without kinds", filters: [Filter(kinds: [1]), Filter(limit: 3)], operation: .req,
      error: .filterWithoutKinds),
    RejectCase(
      name: "COUNT with kind 4", filters: [Filter(kinds: [1, 4])], operation: .count, error: .dmKindsInNegentropyOrCount
    ),
    RejectCase(
      name: "COUNT with kind 1059", filters: [Filter(kinds: [1059])], operation: .count,
      error: .dmKindsInNegentropyOrCount),
    RejectCase(
      name: "COUNT without kinds", filters: [Filter(authors: [TestKeys.author(0)])], operation: .count,
      error: .filterWithoutKinds),
  ]

  @Test(arguments: rejectCases)
  func rejectsAtPlanning(_ testCase: RejectCase) {
    #expect(throws: testCase.error) {
      try RequestPlanner.plan(testCase.filters, operation: testCase.operation, limits: Self.open)
    }
  }

  @Test func dmKindsAreFineInAPlainREQ() throws {
    let chunks = try RequestPlanner.plan([Filter(kinds: [4, 1059])], limits: Self.open)
    #expect(chunks == [[Filter(kinds: [4, 1059])]])
  }

  @Test func learnedClassesAndRefusedShapesStopPlanning() {
    var learned = LearnedLimits()
    learned.classes = [.writeOnly]
    #expect(throws: PlanningError.relayClass(.writeOnly)) {
      try RequestPlanner.plan([Filter(kinds: [1])], limits: Self.open, learned: learned)
    }
    learned = LearnedLimits()
    let filter = Filter(authors: [TestKeys.author(1), TestKeys.author(0)], kinds: [1])
    learned.refusedShapes[filter.shape] = 2
    #expect(throws: Never.self) { try RequestPlanner.plan([filter], limits: Self.open, learned: learned) }
    learned.refusedShapes[Filter(authors: [TestKeys.author(0), TestKeys.author(1)], kinds: [1]).shape] = 3
    #expect(throws: PlanningError.refusedShape(filter.shape)) {
      try RequestPlanner.plan([filter], limits: Self.open, learned: learned)
    }
  }

  @Test func normalisesForAStableIdentityAndClampsTheLimit() throws {
    let authors = [TestKeys.author(3), TestKeys.author(1), TestKeys.author(2), TestKeys.author(1)]
    let limits = EffectiveLimits(information: RelayInformation(maxLimit: 100), learned: LearnedLimits())
    let chunks = try RequestPlanner.plan([Filter(authors: authors, kinds: [6, 1, 6], limit: 500)], limits: limits)
    let planned = try #require(chunks.first?.first)
    #expect(planned.authors == Array(Set(authors)).sorted())
    #expect(planned.kinds == [1, 6])
    #expect(planned.limit == 100)
    #expect(planned.shape == Filter(authors: authors.reversed(), kinds: [1, 6]).shape)
    let small = try RequestPlanner.plan([Filter(kinds: [1], limit: 20)], limits: limits)
    #expect(small.first?.first?.limit == 20)
  }

  @Test(arguments: [0, -1])
  func advertisedLimitsBelowOneAreAbsent(_ value: Int) {
    let information = RelayInformation(maxLimit: value, maxMessageLength: value)
    let limits = EffectiveLimits(information: information, learned: LearnedLimits())
    #expect(limits.maxLimit == nil)
    #expect(limits.maxMessageLength == nil)
  }

  @Test func homeFiltersSplitIntoKindClasses() throws {
    let filter = Filter(authors: [TestKeys.author(0)], kinds: [7, 1, 0, 9735, 6, 3], limit: 50)
    let chunks = try RequestPlanner.plan([filter], splitKindClasses: true, limits: Self.open)
    #expect(chunks.count == 1)
    #expect(chunks[0].map(\.kinds) == [[1, 6], [7], [9735], [0, 3]])
    #expect(chunks[0].allSatisfy { $0.limit == 50 && $0.authors == [TestKeys.author(0)] })
  }

  @Test func chunksByMaxFilters() throws {
    let filters = (0..<5).map { Filter(authors: [TestKeys.author($0)], kinds: [0]) }
    let limits = EffectiveLimits(information: RelayInformation(maxFilters: 2), learned: LearnedLimits())
    let chunks = try RequestPlanner.plan(filters, limits: limits)
    #expect(chunks.map(\.count) == [2, 2, 1])
    #expect(chunks.flatMap { $0 } == filters)
  }

  @Test func chunksByMessageLengthWithoutLosingAuthors() throws {
    let authors = (0..<200).map(TestKeys.author)
    let limits = EffectiveLimits(information: RelayInformation(maxMessageLength: 4000), learned: LearnedLimits())
    let chunks = try RequestPlanner.plan([Filter(authors: authors, kinds: [1], limit: 10)], limits: limits)
    #expect(chunks.count > 1)
    for chunk in chunks {
      #expect(RequestPlanner.encodedLength(chunk, operation: .req) <= 4000)
      let message = ClientMessage.req(subscriptionID: String(repeating: "s", count: 24), filters: chunk)
      #expect(try message.encoded().count <= 4000)
    }
    let planned = chunks.flatMap { $0 }.flatMap { $0.authors ?? [] }
    #expect(planned.sorted() == authors.sorted())
  }

  @Test func aFilterThatCannotFitIsRefused() {
    let limits = EffectiveLimits(information: RelayInformation(maxMessageLength: 60), learned: LearnedLimits())
    #expect(throws: PlanningError.filterTooLarge) {
      try RequestPlanner.plan([Filter(authors: [TestKeys.author(0)], kinds: [1])], limits: limits)
    }
  }

  @Test func effectiveLimitsDefaultToTenAndTakeTheLearnedCap() {
    #expect(Self.open.maxSubscriptions == 10)
    var learned = LearnedLimits()
    learned.concurrencyCap = 4
    #expect(
      EffectiveLimits(information: RelayInformation(maxSubscriptions: 20), learned: learned).maxSubscriptions == 4)
    learned.concurrencyCap = 0
    #expect(EffectiveLimits(information: RelayInformation(), learned: learned).maxSubscriptions == 1)
  }
}
