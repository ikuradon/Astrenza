import AstrenzaDesign
import Store
import SwiftUI

/// What iOS itself measured of the app (docs/spec.md, "Data use"): the newest day it told of, and a way to the others.
/// A count of its own beside the app's, over days of its own.
struct MeasuredUseSection: View {
  let days: [MeasuredUse]

  var body: some View {
    Section {
      if let newest = days.first {
        Text(verbatim: newest.span)
          .accessibilityIdentifier("dataUse.measured")
        MeasuredUseRows(use: newest)
        if days.count > 1 {
          NavigationLink("Earlier days") { MeasuredUseDays(days: Array(days.dropFirst())) }
            .accessibilityIdentifier("dataUse.measured.days")
        }
      } else {
        EmptyLine(Text("No measurements yet"))
      }
    } header: {
      Text("Measured by iOS")
    } note: {
      Text(
        """
        Once a day iOS tells the app what it used in 24 hours, for everything it did. Those are other hours than above, \
        so the two do not add up. It stays on this device.
        """)
    }
  }
}

private struct MeasuredUseDays: View {
  let days: [MeasuredUse]

  var body: some View {
    Form {
      ForEach(days) { day in
        Section {
          MeasuredUseRows(use: day)
        } header: {
          Text(verbatim: day.span)
        }
      }
    }
    .navigationTitle("Measured by iOS")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// What iOS did not say has no row: none is not nothing.
private struct MeasuredUseRows: View {
  let use: MeasuredUse

  var body: some View {
    if let wifi = use.wifi { LabeledContent("Wi-Fi") { Text(verbatim: StorageView.size(wifi)) } }
    if let mobile = use.mobile { LabeledContent("On mobile data") { Text(verbatim: StorageView.size(mobile)) } }
    if let processor = use.processor { LabeledContent("Processor time") { Text(verbatim: Self.time(processor)) } }
    if let onScreen = use.onScreen { LabeledContent("On the screen") { Text(verbatim: Self.time(onScreen)) } }
  }

  private static func time(_ seconds: Double) -> String {
    Duration.seconds(seconds.rounded())
      .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
  }
}

extension MeasuredUse {
  /// iOS' day with its hours: it need not begin at midnight.
  fileprivate var span: String {
    (began..<max(began, ended)).formatted(.interval.month(.abbreviated).day().hour().minute())
  }
}
