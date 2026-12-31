import Foundation
import Observation
import SwiftUI

/// The sheets over the tabs, when a notification is tapped (docs/spec.md, "Notifications"): they make way for what it
/// opens, unless something is being written in one of them.
@MainActor @Observable
final class OpenSheets {
  /// Counts the times they made way: a view that opened one itself closes it then (`makesWay`).
  private(set) var closings = 0
  /// The places something is being written in.
  @ObservationIgnored private var written: Set<UUID> = []
  /// Called when a place that can be written in is gone and nothing is being written in any other. Not when a field was
  /// only emptied: somebody is at it still.
  @ObservationIgnored var areDone: () -> Void = {}

  var areWrittenIn: Bool { !written.isEmpty }

  func close() { closings += 1 }

  func mark(_ place: UUID, _ isWriting: Bool) {
    if isWriting { written.insert(place) } else { written.remove(place) }
  }

  func isGone(_ place: UUID) {
    written.remove(place)
    if written.isEmpty { areDone() }
  }

  /// Without an animation: the app is only coming to the front, and a page pushed while a sheet goes down gets no title.
  static func atOnce(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
  }
}

extension EnvironmentValues {
  @Entry var openSheets: OpenSheets?
}

extension View {
  /// Something is being written here that would be lost with the sheet. Every sheet and page with a field says so.
  func holdsWriting(_ isWriting: Bool) -> some View { modifier(HoldsWriting(isWriting: isWriting)) }

  /// Closes what this view itself opened over the tabs.
  func makesWay(_ close: @escaping () -> Void) -> some View { modifier(MakesWay(close: close)) }
}

private struct HoldsWriting: ViewModifier {
  let isWriting: Bool
  @State private var place = UUID()
  @Environment(\.openSheets) private var sheets

  func body(content: Content) -> some View {
    content
      // Also back from a page that lay over it.
      .onAppear { sheets?.mark(place, isWriting) }
      .onChange(of: isWriting) { sheets?.mark(place, isWriting) }
      .onDisappear { sheets?.isGone(place) }
  }
}

private struct MakesWay: ViewModifier {
  let close: () -> Void
  @Environment(\.openSheets) private var sheets

  func body(content: Content) -> some View {
    content.onChange(of: sheets?.closings) { close() }
  }
}
