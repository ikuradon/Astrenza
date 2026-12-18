import Foundation
import Testing

@testable import TimelineSpikeKit

private func fling(_ built: TestGesture.Built) -> ProbePhaseRecord {
  TestList.record(
    .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex,
    decay: nil)
}

/// The same gesture with when UIKit handled the pan's end and whether the list was decelerating at the lift
/// update's first probe callback recorded.
private func recorded(_ built: TestGesture.Built, endedAfterLift seconds: Double, decelerating: Bool)
  -> TestGesture.Built
{
  var built = built
  built.gesture.panEndedTime = built.frames[built.lift].time + seconds
  built.gesture.listAtLiftUpdate = decelerating ? .decelerating : .notYetDecelerating
  return built
}

/// What the probe records about the lift's delivery (`GestureRecord.panEndedTime`,
/// `GestureRecord.listAtLiftUpdate`) and the fitted onset's first-step residual
/// (`ProbePhaseResult.onsetResidual`): data only, read by no rule.
struct LiftDeliveryTests {
  /// A report saved before the fields existed still loads.
  @Test func aGestureRecordWithoutTheLiftDeliveryFieldsDecodes() throws {
    let json = #"{"panBegan":true,"panBeganFrame":3,"liftFrame":23,"liftTime":0.377,"liftVelocity":-900}"#
    let old = try JSONDecoder().decode(GestureRecord.self, from: Data(json.utf8))
    #expect(old.liftFrame == 23)
    #expect(old.panEndedTime == nil)
    #expect(old.listAtLiftUpdate == nil)
    var record = old
    record.panEndedTime = 0.386
    record.listAtLiftUpdate = .notYetDecelerating
    #expect(try JSONDecoder().decode(GestureRecord.self, from: JSONEncoder().encode(record)) == record)
  }

  /// The evaluator's whole result is the same with and without the fields, a late or an early pan end, for a
  /// passing fling and for the fault control's real 1.5 pt jump at the first deceleration step, which still fails.
  @Test func theLiftDeliveryFieldsChangeNoResult() {
    let clean = TestGesture().build()
    var jump = TestGesture().build()
    for index in (jump.lift + 1)..<jump.frames.count { jump.frames[index].shift = 1.5 }
    for built in [clean, jump] {
      let without = TestList.evaluate(fling(built))
      for (seconds, decelerating) in [(0.002, true), (0.006, false)] {
        #expect(
          TestList.evaluate(fling(recorded(built, endedAfterLift: seconds, decelerating: decelerating))) == without)
      }
    }
    #expect(TestList.evaluate(fling(clean)).passed)
    #expect(TestList.evaluate(fling(jump)).verdict == .failed)
  }

  @Test func aNormalFlingsOnsetResidualIsNearZero() throws {
    let residual = try #require(TestList.evaluate(fling(TestGesture().build())).onsetResidual)
    #expect(abs(residual) < 0.2)
  }

  /// The content moves up (negative velocity): a first step 1.5 pt short leaves the content 1.5 pt lower than
  /// the fit, a negative residual in the fling's direction.
  @Test func aShortFirstStepHasANegativeOnsetResidual() throws {
    var built = TestGesture().build()
    for index in (built.lift + 1)..<built.frames.count { built.frames[index].shift = 1.5 }
    let residual = try #require(TestList.evaluate(fling(built)).onsetResidual)
    #expect(residual < -0.5)
    var long = TestGesture().build()
    for index in (long.lift + 1)..<long.frames.count { long.frames[index].shift = -1.5 }
    #expect(try #require(TestList.evaluate(fling(long)).onsetResidual) > 0.5)
  }

  /// A touch gap before the lift fits no onset (`FlingStart.afterFirstStep`), so there is no residual.
  @Test func noOnsetFittedNoResidual() {
    var built = TestGesture().build()
    let gap = built.lift - 2
    built.frames[gap].finger = built.frames[gap - 1].finger
    built.frames[gap].top = built.frames[gap - 1].top
    let result = TestList.evaluate(fling(built))
    #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift))
    #expect(result.onsetResidual == nil)
    #expect(
      TestList.evaluate(TestList.record(.drag, fling(built).samples, gesture: built.gesture)).onsetResidual == nil)
  }

  /// The re-judge's verdict carries the residual for the strict checker's summary.
  @Test func theRejudgedVerdictCarriesTheOnsetResidual() throws {
    let fixture = ReportRejudgeFixtureTests.fixture()
    let verdicts = try ReportRejudge.rejudge(ReportRejudgeFixtureTests.report([fixture.drag, fixture.fling]))
    #expect(verdicts.map(\.verdict) == ["passed", "passed"])
    #expect(verdicts[0].onsetResidual == nil)
    #expect(abs(try #require(verdicts[1].onsetResidual)) < 0.5)
  }
}
