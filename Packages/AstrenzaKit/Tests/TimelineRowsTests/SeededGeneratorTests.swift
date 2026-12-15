import Testing
import TimelineRows

struct SeededGeneratorTests {
  @Test func sameSeedSameSequence() {
    var first = SeededGenerator(seed: 123)
    var second = SeededGenerator(seed: 123)
    #expect((0..<100).map { _ in first.next() } == (0..<100).map { _ in second.next() })
  }

  @Test func forksAreIndependentAndStable() {
    let base = SeededGenerator(seed: 5)
    var forkA = base.fork(1)
    var forkB = base.fork(2)
    var forkAAgain = base.fork(1)
    let valueA = forkA.next()
    #expect(valueA != forkB.next())
    #expect(valueA == forkAAgain.next())
  }

  @Test func unitStaysInRange() {
    var generator = SeededGenerator(seed: 1)
    for _ in 0..<10_000 {
      let value = generator.unit()
      #expect(value >= 0 && value < 1)
    }
  }
}
