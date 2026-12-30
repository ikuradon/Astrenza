import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Drives the machine with one clock: wall time runs with the monotonic one.
struct OutboxDriver {
  static let start: Int64 = 1_700_000_000
  static let relayA: RelayURL = "wss://out-a.example.com"
  static let relayB: RelayURL = "wss://out-b.example.com"

  var machine = OutboxMachine()
  var now = Instant.zero
  /// The timer the machine asked for.
  var timer: Instant?
  var saved: [EventID: OutboxEntry] = [:]

  var unixTime: Int64 { Self.start + now.milliseconds / 1000 }

  static func event(_ number: Int = 0) -> Event {
    TestSigner(label: "outbox-machine").sign(createdAt: start, kind: 1, content: "post \(number)")
  }

  func entry(_ event: Event, relays: [RelayURL] = [relayA, relayB], isPlanned: Bool = true) -> OutboxEntry {
    OutboxEntry(
      event: event, createdAt: unixTime, relays: relays.map { OutboxRelay(relay: $0) }, isPlanned: isPlanned)
  }

  /// Feeds the input; returns the relays an event is sent to, in order.
  @discardableResult mutating func feed(_ input: OutboxMachine.Input) -> [RelayURL] {
    commands(input).compactMap { if case .send(_, let relay) = $0 { relay } else { nil } }
  }

  mutating func commands(_ input: OutboxMachine.Input) -> [OutboxMachine.Command] {
    let commands = machine.handle(input, now: now, unixTime: unixTime)
    for command in commands {
      switch command {
      case .scheduleTimer(let at): timer = at
      case .cancelTimer: timer = nil
      case .save(let entry): saved[entry.id] = entry
      case .finished(let entry): saved[entry.id] = nil
      default: break
      }
    }
    return commands
  }

  /// Fires the machine's timers until then; returns the sends with the seconds they went out after the start.
  mutating func advance(to end: Instant) -> [(seconds: Int64, relay: RelayURL)] {
    var sends: [(Int64, RelayURL)] = []
    while let next = timer, next <= end {
      now = max(now, next)
      timer = nil
      sends += feed(.timer).map { (now.milliseconds / 1000, $0) }
    }
    now = end
    return sends
  }

  mutating func answer(_ relay: RelayURL, _ event: Event, _ accepted: Bool, _ reason: String = "") {
    feed(.answered(relay, event.id, accepted: accepted, reason: RelayReason(reason)))
  }

  func status(_ event: Event) -> OutboxEntry.Status? { machine.entries[event.id]?.status }

  func relay(_ relay: RelayURL, of event: Event) -> OutboxRelay? {
    machine.entries[event.id]?.relays.first { $0.relay == relay }
  }
}

struct OutboxMachineTests {
  private typealias Driver = OutboxDriver
  private let event = OutboxDriver.event()

  @Test func oneOKMarksItSentAndTheOthersAreTriedForThreeDays() {
    var driver = Driver()
    #expect(driver.feed(.added(driver.entry(event))) == [Driver.relayA, Driver.relayB])
    driver.answer(Driver.relayA, event, true)
    #expect(driver.status(event) == .sent)
    // Relay B never answers: each try ends at the time limit, and the next one waits longer, up to two hours.
    let tries = driver.advance(to: .seconds(OutboxMachine.lifetime - 1))
    #expect(tries.allSatisfy { $0.relay == Driver.relayB })
    let times = tries.map(\.seconds)
    let longest: Int64 = 2 * 3600 + 30
    #expect(times.prefix(4) == [60, 150, 300, 570])
    #expect(times[times.count - 1] - times[times.count - 2] == longest)
    // The first one went out with the entry.
    #expect(driver.saved[event.id]?.relays[1].attempts == tries.count + 1, "the tries survive a relaunch")
    _ = driver.advance(to: .seconds(OutboxMachine.lifetime))
    #expect(driver.machine.entries.isEmpty && driver.saved.isEmpty, "given up, and done")
    #expect(driver.timer == nil)
  }

  @Test func anEntryFailsOnceEveryRelayRefusedItForGood() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    driver.answer(Driver.relayA, event, false, "blocked: not on the list")
    #expect(driver.status(event) == .waiting)
    driver.answer(Driver.relayB, event, false, "restricted: members only")
    #expect(driver.status(event) == .failed)
    #expect(driver.advance(to: .seconds(OutboxMachine.lifetime * 2)).isEmpty, "nothing is tried any more")
    #expect(driver.saved[event.id]?.status == .failed, "it stays until the user decides")
    #expect(driver.relay(Driver.relayA, of: event)?.reason == "blocked: not on the list")

    // Try again: every relay, planned again, for another three days.
    let commands = driver.commands(.retry(event.id))
    #expect(commands.contains(.plan(event.id)) && commands.contains(.send(event.id, Driver.relayA)))
    driver.feed(.planned(event.id, [Driver.relayA, Driver.relayB]))
    #expect(driver.status(event) == .waiting)
    driver.answer(Driver.relayB, event, false, "duplicate: already have it")
    #expect(driver.status(event) == .sent, "a relay that has it took it")
    driver.answer(Driver.relayA, event, true)
    #expect(driver.saved.isEmpty)
  }

  @Test func rateLimitsAndErrorsAreTriedAgainUntilTheTimeIsOver() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    driver.answer(Driver.relayA, event, false, "rate-limited: slow down")
    driver.answer(Driver.relayB, event, false, "error: disk")
    #expect(driver.status(event) == .waiting)
    #expect(driver.advance(to: .seconds(30)).map(\.relay) == [Driver.relayA, Driver.relayB])
    _ = driver.advance(to: .seconds(OutboxMachine.lifetime))
    #expect(driver.status(event) == .failed)
    #expect(driver.relay(Driver.relayB, of: event)?.reason == "error: disk")
  }

  @Test func offlineSendsNothingAndCostsNoAttempt() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    // On its way when the path goes: the pool must not send it by itself later.
    let commands = driver.commands(.online(false))
    #expect(commands.contains(.withdraw(event.id, Driver.relayA)))
    let second = Driver.event(1)
    #expect(driver.feed(.added(driver.entry(second, isPlanned: false))).isEmpty)
    #expect(driver.advance(to: .seconds(3600)).isEmpty)
    #expect(driver.relay(Driver.relayA, of: event)?.attempts == 0)
    let back = driver.commands(.online(true))
    #expect(back.contains(.send(event.id, Driver.relayA)) && back.contains(.send(event.id, Driver.relayB)))
    #expect(back.contains(.plan(second.id)))
    // A relay that failed before is not waited for after the return.
    driver.answer(Driver.relayA, event, false, "error: busy")
    driver.feed(.online(false))
    #expect(driver.commands(.online(true)).contains(.send(event.id, Driver.relayA)))
  }

  /// The path goes just as the event goes out, before the relay is known to be connected. It may be there: a deletion
  /// must reach that relay, not only this device.
  @Test func aSendCutOffMayHaveArrived() {
    for cut in [OutboxMachine.Input.online(false), .sessionClosed(Driver.relayA)] {
      var driver = Driver()
      driver.feed(.added(driver.entry(event, relays: [Driver.relayA])))
      driver.feed(.status(Driver.relayA, .connecting, asksUser: false))
      driver.feed(cut)
      #expect(driver.machine.holders(of: event.id) == [Driver.relayA], "\(cut)")
    }
  }

  /// An entry of an earlier run goes on with its wait; one whose three days passed meanwhile fails without another try.
  @Test func restoredEntriesGoOnWhereTheyWere() {
    var driver = Driver()
    var waiting = driver.entry(event, relays: [Driver.relayA])
    waiting.relays[0].attempts = 3
    waiting.relays[0].notBefore = Driver.start + 100
    var old = driver.entry(Driver.event(1), relays: [Driver.relayB])
    old.createdAt -= OutboxMachine.lifetime
    #expect(driver.feed(.restored([waiting, old])).isEmpty)
    #expect(driver.status(old.event) == .failed)
    #expect(driver.advance(to: .seconds(100)).map(\.relay) == [Driver.relayA])
  }

  @Test func aQuestionToTheUserHoldsTheSendAndABrokenConnectionEndsIt() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    driver.feed(.status(Driver.relayA, .open, asksUser: true))
    driver.feed(.status(Driver.relayB, .connecting, asksUser: false))
    driver.feed(.status(Driver.relayB, .waiting, asksUser: false))
    #expect(driver.relay(Driver.relayB, of: event)?.attempts == 1, "no connection: the next try waits at once")
    #expect(driver.machine.holders(of: event.id) == [Driver.relayA])
    _ = driver.advance(to: .seconds(100))
    #expect(driver.machine.isSending(event.id, to: Driver.relayA))
    #expect(driver.relay(Driver.relayA, of: event)?.attempts == 0, "the question is still open")
    // Answered: the relay has the usual time from here.
    driver.feed(.status(Driver.relayA, .open, asksUser: false))
    _ = driver.advance(to: .seconds(129))
    #expect(driver.relay(Driver.relayA, of: event)?.attempts == 0)
    _ = driver.advance(to: .seconds(130))
    #expect(driver.relay(Driver.relayA, of: event)?.attempts == 1)
    #expect(driver.status(event) == .waiting)
  }

  @Test func aSendWithoutASocketWaitsForItsTurn() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    driver.feed(.noSocket(Driver.relayB, event.id))
    #expect(driver.advance(to: .seconds(10)).isEmpty)
    #expect(driver.feed(.sessionClosed("wss://other.example.com")) == [Driver.relayB])
    // The shell took the session away under the send: it goes out again, and no attempt is counted.
    #expect(driver.feed(.sessionClosed(Driver.relayB)) == [Driver.relayB])
    #expect(driver.relay(Driver.relayB, of: event)?.attempts == 0)
  }

  /// The account's own relays get it at once; the people's join when their lists are known, and until then it does not
  /// fail.
  @Test func thePeoplesRelaysJoinLater() {
    var driver = Driver()
    #expect(driver.feed(.added(driver.entry(event, relays: [Driver.relayA], isPlanned: false))) == [Driver.relayA])
    driver.answer(Driver.relayA, event, false, "blocked: no")
    #expect(driver.status(event) == .waiting)
    #expect(driver.feed(.planned(event.id, [Driver.relayA, Driver.relayB])) == [Driver.relayB])
    driver.answer(Driver.relayB, event, true)
    #expect(driver.machine.entries.isEmpty)
  }

  /// It is out already, so a broadcast no relay takes is over, not "not sent"; what the account wrote stays for the user.
  @Test func aBroadcastNoRelayTookIsDone() {
    var driver = Driver()
    let broadcast = OutboxEntry(
      event: event, createdAt: driver.unixTime, relays: [OutboxRelay(relay: Driver.relayA)], isPlanned: true,
      isBroadcast: true)
    driver.feed(.added(broadcast))
    driver.answer(Driver.relayA, event, false, "blocked: no")
    #expect(driver.machine.entries.isEmpty && driver.saved.isEmpty)
  }

  /// A post one relay took and the other did not, and a third is picked: the first is not sent it again before it is
  /// picked too. It may have the post even when it refuses it then, so a deletion still goes there.
  @Test func moreRelaysJoinWhatIsStillHere() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    driver.answer(Driver.relayB, event, false, "error: disk")
    #expect(driver.machine.entries[event.id]?.isUnderWay == true)
    let relayC: RelayURL = "wss://out-c.example.com"
    #expect(driver.feed(.broadcast(event.id, [Driver.relayB, relayC])) == [Driver.relayB, relayC], "another try now")
    driver.answer(Driver.relayA, event, true)
    driver.answer(Driver.relayB, event, false, "error: disk")
    #expect(driver.machine.entries[event.id]?.isUnderWay == true)
    driver.answer(relayC, event, true)
    #expect(driver.machine.entries[event.id]?.isUnderWay == false, "the last one is tried for days")
    #expect(driver.status(event) == .sent)
    #expect(driver.feed(.broadcast(event.id, [Driver.relayA])) == [Driver.relayA], "it lost the post")
    driver.answer(Driver.relayA, event, false, "blocked: no")
    #expect(driver.relay(Driver.relayA, of: event)?.progress == .refused)
    #expect(driver.machine.holders(of: event.id).contains(Driver.relayA))
  }

  @Test func aDroppedEntryIsTakenBackFromThePool() {
    var driver = Driver()
    driver.feed(.added(driver.entry(event)))
    let commands = driver.commands(.dropped([event.id]))
    #expect(commands.filter { if case .withdraw = $0 { true } else { false } }.count == 2)
    #expect(commands.contains(.cancelTimer))
    driver.answer(Driver.relayA, event, true)
    #expect(driver.machine.entries.isEmpty && driver.machine.busyRelays.isEmpty)
  }
}
