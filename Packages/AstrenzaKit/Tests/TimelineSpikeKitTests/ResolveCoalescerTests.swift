import Testing

@testable import TimelineSpikeKit

struct ResolveCoalescerTests {
  @Test func manyResolvesDueWithinOneTickProduceOneBatch() {
    var coalescer = ResolveCoalescer<Int>()
    for item in 0..<500 { coalescer.schedule(item, dueAt: 1.0 + Double(item) * 0.000_01) }
    #expect(coalescer.tick(now: 0.99) == nil)
    let batch = coalescer.tick(now: 1.0 + 1.0 / 60)
    #expect(batch?.items.count == 500)
    #expect(coalescer.tick(now: 1.0 + 2.0 / 60) == nil)
    #expect(coalescer.pendingCount == 0)
  }

  @Test func nothingIsDroppedOrReleasedTwiceForSeededSchedules() {
    for seed in UInt64(0)..<20 {
      var generator = SeededGenerator(seed: seed)
      var coalescer = ResolveCoalescer<Int>()
      let count = 2_000
      for item in 0..<count { coalescer.schedule(item, dueAt: generator.double(in: 0...3)) }
      var released: [Int] = []
      var batches = 0
      var now = 0.0
      while now <= 3.1 {
        let held = generator.chance(0.1)
        if let batch = coalescer.tick(now: now, isAllowed: { held ? !$0.isMultiple(of: 7) : true }) {
          released += batch.items
          batches += 1
        }
        now += 1.0 / 120
      }
      if let batch = coalescer.tick(now: 10) { released += batch.items }
      #expect(released.count == count, "seed \(seed)")
      #expect(Set(released).count == count, "seed \(seed)")
      #expect(batches <= Int(3.1 * 120) + 1, "seed \(seed): at most one batch per tick")
    }
  }

  @Test func orderingIsDeterministicForASeed() {
    func run(seed: UInt64) -> (batches: [[Int]], due: [Double]) {
      var generator = SeededGenerator(seed: seed)
      var coalescer = ResolveCoalescer<Int>()
      // Coarse due times force many ties, which must break by scheduling order.
      let due = (0..<1_000).map { _ in Double(generator.int(in: 0...30)) / 10 }
      for (item, time) in due.enumerated() { coalescer.schedule(item, dueAt: time) }
      var batches: [[Int]] = []
      var now = 0.0
      while now <= 3.1 {
        if let batch = coalescer.tick(now: now) { batches.append(batch.items) }
        now += 1.0 / 60
      }
      return (batches, due)
    }
    let first = run(seed: 9)
    #expect(first.batches == run(seed: 9).batches)
    for batch in first.batches {
      let ordered = zip(batch, batch.dropFirst()).allSatisfy { earlier, later in
        first.due[earlier] < first.due[later] || (first.due[earlier] == first.due[later] && earlier < later)
      }
      #expect(ordered, "seed 9")
    }
  }

  @Test func tiesReleaseInSchedulingOrder() {
    var coalescer = ResolveCoalescer<String>()
    coalescer.schedule("b", dueAt: 1)
    coalescer.schedule("a", dueAt: 1)
    coalescer.schedule("early", dueAt: 0.5)
    #expect(coalescer.tick(now: 1)?.items == ["early", "b", "a"])
  }

  @Test func heldItemsStayPendingAndReleaseLater() {
    var coalescer = ResolveCoalescer<Int>()
    for item in 0..<10 { coalescer.schedule(item, dueAt: 0) }
    #expect(coalescer.tick(now: 0, isAllowed: { $0 < 5 })?.items == [0, 1, 2, 3, 4])
    #expect(coalescer.pendingCount == 5)
    #expect(coalescer.tick(now: 0.1, isAllowed: { _ in false }) == nil)
    #expect(coalescer.tick(now: 0.2)?.items == [5, 6, 7, 8, 9])
  }

  @Test func windowModeReleasesAtMostOncePerWindow() {
    var coalescer = ResolveCoalescer<Int>(mode: .loadWindow)
    var batches: [CoalescedBatch<Int>] = []
    var now = 0.0
    var item = 0
    while now < 1.0 {
      coalescer.schedule(item, dueAt: now)
      item += 1
      if let batch = coalescer.tick(now: now) { batches.append(batch) }
      now += 1.0 / 120
    }
    #expect(batches.count <= 11)
    for (earlier, later) in zip(batches, batches.dropFirst()) {
      #expect(later.time - earlier.time >= 0.1 - 1e-9)
    }
    let remaining = coalescer.drainAll()
    #expect(batches.flatMap(\.items).count + remaining.count == item)
  }
}

extension CoalescedBatch: Equatable where Item: Equatable {
  public static func == (lhs: CoalescedBatch, rhs: CoalescedBatch) -> Bool {
    lhs.time == rhs.time && lhs.items == rhs.items
  }
}
