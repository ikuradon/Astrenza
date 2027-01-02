import AstrenzaDesign
import DirectMessages
import SignerCore
import SwiftUI

/// Why messages stay closed that a remote signer was asked to open (docs/spec.md, "Direct messages").
enum SignerNotice: Equatable {
  /// It said no to several in a row, in these words when they are known: it is not asked any more.
  case refused(String?)
  /// The same, but it said nothing.
  case silent
  /// Nobody could ask it. That happens by itself again.
  case unreachable
  /// The same, and it is an app on this device.
  case notRunning
  /// It opened others.
  case left(Int)

  /// Nil: it opened everything.
  @MainActor init?(_ reading: SignerReading) {
    switch reading.stopped {
    case .refused?:
      guard case .refused(let words)? = reading.failure else {
        self = .refused(reading.failure?.message)
        return
      }
      self = .refused(words.map { String(localized: "It says: \(NotSentSection.line($0))") })
    case .silent?: self = .silent
    case nil:
      guard reading.left > 0 else { return nil }
      self = .left(reading.left)
    }
  }

  var title: LocalizedStringKey {
    switch self {
    case .refused: "Your signer does not open your messages"
    case .silent: "Your signer does not answer"
    case .unreachable: "Your signer cannot be reached"
    case .notRunning: "Your signer on this iPhone does not answer"
    case .left(let count): "Your signer did not open \(count) messages"
    }
  }

  var advice: String {
    switch self {
    case .refused:
      String(
        localized: """
          Allow Astrenza to read and write messages there. If you connected it before Astrenza had messages, \
          disconnect it in Settings, under Private key or signer, and connect it again.
          """)
    case .silent: String(localized: "Open it and see whether it waits for you.")
    case .unreachable: String(localized: "Your messages are opened once it is there again.")
    case .notRunning: String(localized: "Open it and see whether it runs. Your messages are opened once it answers.")
    case .left: String(localized: "It said no, or nothing.")
    }
  }

  var words: String? { if case .refused(let words) = self { words } else { nil } }
}

/// The notice in the list of conversations, with the button that asks the signer again.
struct SignerNoticeRow: View {
  let notice: SignerNotice
  let model: MessagesModel
  @Environment(\.showSettings) private var showSettings

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(notice.title, systemImage: "key.radiowaves.forward").font(.role(.noticeTitle))
      Group {
        if let words = notice.words { Text(verbatim: words) }
        Text(verbatim: notice.advice)
      }
      .font(.role(.noticeText))
      .foregroundStyle(.textSecondary)
      Button("Read messages") { Task { await model.askSignerAgain() } }
        .buttonStyle(.borderedProminent)
        .tint(.accentFill)
        .accessibilityIdentifier("messages.askSigner")
      if case .refused = notice, let showSettings {
        Button {
          showSettings.handler(.signing)
        } label: {
          Text("Open Settings").takesTapsInLine(.usual)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("messages.openSettings")
      }
    }
    .padding(.vertical, 6)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("messages.signer")
  }
}

/// While the signer opens what came: one message after the other, which may take its user a while.
struct SignerAsksRow: View {
  var body: some View {
    HStack(spacing: 10) {
      LoadingPlanet(size: .small).accessibilityHidden(true)
      Text("Your signer opens your messages, one after the other.")
        .font(.role(.detail))
        .foregroundStyle(.textSecondary)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("messages.signerReads")
  }
}
