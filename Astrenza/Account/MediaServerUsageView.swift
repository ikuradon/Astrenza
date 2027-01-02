import AstrenzaDesign
import Foundation
import MediaServerCore
import SwiftUI

/// How much came through the preview server, beside what the originals would have weighed; for whoever it belongs to also
/// what it sent to everybody.
struct MediaServerUsageSections: View {
  let usage: MediaServerUsage

  var body: some View {
    Section {
      LabeledContent("Today") { Text(Self.words(usage.today)) }.accessibilityIdentifier("mediaServer.usage.today")
      LabeledContent("This month") { Text(Self.words(usage.month)) }
        .accessibilityIdentifier("mediaServer.usage.month")
      if let left = usage.leftToday {
        LabeledContent("Left for today") { Text(Self.size(left)) }.accessibilityIdentifier("mediaServer.usage.left")
      }
    } header: {
      Text("How much came through it")
    } note: {
      Text("The second size is what the pictures weigh on their own sites. The server's day ends at midnight UTC.")
    }
    if let total = usage.total {
      Section {
        LabeledContent("Sent today") { Text(Self.size(total.sentToday)) }
          .accessibilityIdentifier("mediaServer.total.today")
        LabeledContent("Sent this month") { Text(Self.size(total.sentThisMonth)) }
          .accessibilityIdentifier("mediaServer.total.month")
        if let cache = total.cache {
          LabeledContent("Kept on the server") { Text(Self.size(cache)) }
            .accessibilityIdentifier("mediaServer.total.cache")
        }
      } header: {
        Text("Your server, for everybody together")
      }
    }
  }

  /// Small pictures may weigh as much as their originals, and there is nothing to compare then.
  static func words(_ amount: MediaServerUsage.Amount) -> String {
    guard amount.sent > 0 else { return String(localized: "Nothing yet") }
    guard amount.originals > amount.sent else { return size(amount.sent) }
    return String(localized: "\(size(amount.sent)) instead of \(size(amount.originals))")
  }

  static func size(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) }
}
