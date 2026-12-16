import Foundation
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A row taller than the viewport that is the only visible row (its top above the ruler, the next row below
/// the screen) is the anchor: its own growth keeps it in place, and it is the reading position that a
/// relaunch restores.
@MainActor
@Suite(.serialized)
struct SingleTallRowTests {
  static let tall = TimelineRowID("e00112")

  /// Seed 1 without resolves: e00112 grown by 1600 pt, parked at -100 pt; +100 pt on it while the list
  /// rests must not move it.
  @Test func onlyVisibleRowKeepsItsPlaceWhenItGrows() {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    Self.park(sim)
    #expect(sim.visibleRows().map(\.rowID) == [Self.tall], "\(sim.state())")
    #expect(sim.controller.currentReference()?.id == Self.tall, "\(sim.state())")
    sim.begin("growth of the only visible row", moving: false)
    sim.store.enqueue(.growth(Self.tall, points: 100))
    sim.idle(10)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(sim.topAnchor().map { $0.frame.rowID == Self.tall && abs($0.offset + 100) < 1e-6 } == true)
  }

  /// The parked row is the persisted reading position, and a relaunch (same structure and growth) shows it
  /// at -100 pt in its first laid-out frame and keeps it there through another growth.
  @Test func singleTallRowIsRestoredAtItsOffset() {
    let sim = ContainerSimulation(seed: 1)
    Self.park(sim)
    let defaults = UserDefaults(suiteName: "SingleTallRowTests") ?? .standard
    sim.store.persistReadingAnchor(to: defaults)
    let persisted = sim.store.loadPersistedAnchor(from: defaults)
    defaults.removePersistentDomain(forName: "SingleTallRowTests")
    sim.tearDown()
    #expect(persisted?.rowID == Self.tall, "persisted \(String(describing: persisted))")
    #expect(persisted.map { abs($0.offset + 100) < 1e-6 } == true, "persisted \(String(describing: persisted))")
    guard let persisted else { return }

    let restored = ContainerSimulation(seed: 1, restoring: persisted) { store in
      store.resolvesEnabled = false
      store.enqueue(.growth(Self.tall, points: 1_600))
      store.tick(now: ContainerSimulation.startTime)
    }
    defer { restored.tearDown() }
    restored.begin("restore of a single tall row", moving: false)
    let row = restored.visibleRows().first { $0.rowID == Self.tall }
    #expect(row.map { abs($0.minY - Double(restored.viewport.minY) + 100) <= 1 } == true, "\(restored.state())")
    restored.idle(5)
    restored.store.enqueue(.growth(Self.tall, points: 100))
    restored.idle(10)
    #expect(restored.violations.isEmpty, "\(restored.violations.map(\.description))")
  }

  /// No resolves; e00112 grown by 1600 pt and restored at -100 pt, then settled.
  private static func park(_ sim: ContainerSimulation) {
    sim.store.resolvesEnabled = false
    sim.store.enqueue(.growth(tall, points: 1_600))
    sim.idle(2)
    sim.store.requestRestore(TimelineAnchor(rowID: tall, offset: -100), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
  }
}
