import Testing

@testable import AstrenzaCore

struct TimerTableTests {
  @Test func aWakeUpCountsOnlyForThePendingScheduling() {
    var table = TimerTable<String>()
    let first = table.schedule("auth", at: .seconds(30))
    let moved = table.schedule("auth", at: .seconds(60))
    let staleFired = table.fire("auth", token: first)
    #expect(!staleFired, "the moved timer's first wake-up is stale")
    #expect(table.entry(of: "auth")?.deadline == .seconds(60))
    let fired = table.fire("auth", token: moved)
    let firedTwice = table.fire("auth", token: moved)
    #expect(fired)
    #expect(!firedTwice, "a timer fires once")
    #expect(table.isEmpty)
  }

  @Test func aCancelledTimerNeverFires() {
    var table = TimerTable<String>()
    let token = table.schedule("ping", at: .seconds(120))
    let cancelled = table.cancel("ping")
    #expect(cancelled == token)
    let afterCancel = table.fire("ping", token: token)
    #expect(!afterCancel)
    // Scheduled again after the cancel: the old wake-up is still stale.
    let again = table.schedule("ping", at: .seconds(120))
    let stale = table.fire("ping", token: token)
    let current = table.fire("ping", token: again)
    #expect(!stale)
    #expect(current)
  }

  @Test func tokensOfDifferentKeysAreIndependent() {
    var table = TimerTable<String>()
    let ping = table.schedule("ping", at: .seconds(1))
    let idle = table.schedule("idle", at: .seconds(1))
    let crossed = table.fire("idle", token: ping)
    let own = table.fire("idle", token: idle)
    #expect(!crossed)
    #expect(own)
    #expect(table.pendingKeys == ["ping"])
  }

  @Test func wallClockTimesConvertBothWays() {
    let mapping = WallClockMapping(instant: .seconds(100), unixMilliseconds: 1_700_000_000_000)
    #expect(mapping.unixMilliseconds(of: .seconds(40)) == 1_699_999_940_000)
    #expect(mapping.instant(ofUnixMilliseconds: 1_699_999_940_000) == .seconds(40))
    // A time from before this launch's monotonic origin is a negative instant, still ordered.
    #expect(mapping.instant(ofUnixMilliseconds: 1_699_999_000_000) == Instant(milliseconds: -900_000))
  }
}
