import PushCore
import SwiftUI

/// On and off: the state of a push server for an account, the button that changes it, and what goes on or went wrong.
struct PushActionSection: View {
  let place: PushServers.Place
  let offer: PushOffer
  let app: AppModel

  private var push: PushServers { app.alerts.push }
  private var registration: PushRegistration? { push.registration(at: place) }
  /// It sends, so that a change is all there is to sign for.
  private var isOn: Bool { registration?.hasStopped == false }
  /// One of the switches above has to be on first. Who cannot sign cannot tap those, and is told why instead.
  private var waitsForYes: Bool { registration == nil && offer.needsYes }

  var body: some View {
    Section {
      if let registration { PushStateRow(registration: registration) }
      if let run = push.shownRun(at: place, for: offer), run.machine.phase != .idle {
        PushRunRows(place: place, run: run, push: push, isChange: isOn)
      } else {
        let canSign = app.pushSigning(of: place.account) == .signs
        if let obstacle = offer.obstacle, canSign || !waitsForYes {
          Label(waitsForYes ? PushOffer.needsYesLine : obstacle.line, systemImage: "exclamationmark.triangle")
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("push.obstacle")
        } else if !isOn {
          begin
        }
        if isOn, offer.takesChange, push.isUnsaved(place) { begin }
      }
      if registration != nil { PushOffButton(place: place, push: push) }
    } footer: {
      if let footer { Text(verbatim: footer).accessibilityIdentifier("push.footer") }
    }
  }

  @ViewBuilder private var begin: some View {
    switch app.pushSigning(of: place.account) {
    case .signs:
      if isOn {
        Button("Save") { Task { await push.save(place) } }.accessibilityIdentifier("push.save")
      } else {
        Button {
          Task { await push.turnOn(place) }
        } label: {
          registration == nil ? Text("Turn on") : Text("Turn on again")
        }
        .disabled(push.isPhoneBusy)
        .accessibilityIdentifier("push.turnOn")
      }
    case .never:
      Text(
        """
        This account is read-only, and a push server wants its signature. Add its private key or connect a signer to \
        use one.
        """
      )
      .accessibilityIdentifier("push.readOnly")
    case .whenShown:
      Text("This account signs with a remote signer. Switch to this account first, then come back here.")
        .accessibilityIdentifier("push.otherAccount")
    }
  }

  private var footer: String? {
    if isOn {
      // What it was told holds until it hears otherwise.
      guard push.isUnsaved(place) else { return nil }
      return offer.takesChange
        ? String(localized: "The server does not know yet what you changed. Your account signs the change.")
        : String(localized: "It still sends what you chose before, until you turn it off.")
    }
    guard offer.obstacle == nil, push.run(at: place) == nil, app.pushSigning(of: place.account) == .signs else {
      return nil
    }
    return push.isPhoneBusy
      ? String(localized: "Another server is being turned on. One at a time.")
      : String(localized: "Your account signs once. You can turn it off here at any time.")
  }
}

/// It was turned off here, for this account or another one: who it was is not kept.
struct PushEndingRow: View {
  let server: PushOrigin
  let push: PushServers

  var body: some View {
    if push.isEnding(server) {
      HStack(spacing: 10) {
        Text("Telling the server that it is over…")
        ProgressView()
      }
      .foregroundStyle(.secondary)
      .accessibilityIdentifier("push.ending")
    } else if push.isUnconfirmed(server) {
      Label(
        """
        The server did not confirm yet that it was turned off, so it may go on. Astrenza asks again each time you open \
        it.
        """, systemImage: "exclamationmark.triangle"
      )
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("push.unconfirmed")
    }
  }
}

private struct PushStateRow: View {
  let registration: PushRegistration

  var body: some View {
    let isOn = registration.status == .active
    Label(words, systemImage: isOn ? "checkmark.circle.fill" : "exclamationmark.triangle")
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("push.state")
  }

  private var words: LocalizedStringResource {
    switch registration.status {
    case .active: "This server is on"
    case .waiting: "The server’s first push did not arrive yet"
    case .gone: "Its pushes do not reach this iPhone any more"
    case .ended: "The server does not send to this iPhone any more"
    }
  }
}

/// A registration on its way or stopped on it: which step, and what can be done.
private struct PushRunRows: View {
  let place: PushServers.Place
  let run: PushServers.Run
  let push: PushServers
  let isChange: Bool

  var body: some View {
    switch run.machine.phase {
    case .working(let step):
      HStack(spacing: 10) {
        Text(step.now)
        Spacer(minLength: 0)
        ProgressView()
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("push.step")
      if run.isLate {
        Text(
          """
          Nothing came yet. iOS may hold a silent push back, above all in Low Power Mode. Keep waiting, or stop and try \
          again later.
          """
        )
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("push.late")
      }
      // Once the server was told, only its answer says whether it is on.
      if step != .registration {
        Button("Stop", role: .cancel) { push.stop(place) }.accessibilityIdentifier("push.stop")
      }
    case .failed(let step, let problem):
      Label(problem.line(at: step, unsigned: run.unsigned), systemImage: "xmark.octagon")
        .foregroundStyle(.red)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("push.failed")
      Button("Try again") { Task { if isChange { await push.save(place) } else { await push.turnOn(place) } } }
        .disabled(!isChange && push.isPhoneBusy)
        .accessibilityIdentifier("push.again")
    case .idle, .done: EmptyView()
    }
  }
}

/// At once and without a signature, also while the server does not answer.
struct PushOffButton: View {
  let place: PushServers.Place
  let push: PushServers

  var body: some View {
    Button("Turn off", role: .destructive) { Task { await push.turnOff(place) } }
      .accessibilityIdentifier("push.turnOff")
  }
}
