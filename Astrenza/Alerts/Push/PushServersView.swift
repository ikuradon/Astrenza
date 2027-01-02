import AlertCore
import NostrKit
import PushCore
import RelayCore
import SwiftUI

/// The accounts, while push servers are the way: each has its own.
struct PushAccountsSection: View {
  let app: AppModel

  private var push: PushServers { app.alerts.push }

  var body: some View {
    Section {
      ForEach(app.accounts) { entry in
        AccountSettingLink(
          entry: entry, page: .pushServers(entry.account), pictures: app.pictures,
          value: push.state(of: entry.account).name)
      }
    } header: {
      Text("Push servers")
    } footer: {
      Text("Every account chooses its own. Until it has one, only iOS wakes Astrenza for it.")
    }
    .task { push.open() }
  }
}

/// On the page of what an account is told of: the servers it uses hear of a change there only on their own page.
struct UsedPushServersSection: View {
  let account: PublicKey
  let app: AppModel

  private var push: PushServers { app.alerts.push }
  private var places: [PushServers.Place] {
    push.used(by: account).map { PushServers.Place(server: $0, account: account) }
  }

  var body: some View {
    Section {
      ForEach(places, id: \.self) { PushServerLink(place: $0, detail: $0.server.name, push: push) }
    } header: {
      if !places.isEmpty { Text("Push servers") }
    } footer: {
      if places.contains(where: push.isUnsaved) {
        // Not every change can be saved there.
        Text("A push server does not know yet what you changed here. Open it to save the change or to turn it off.")
          .accessibilityIdentifier("push.unsaved")
      }
    }
    .task { await push.readUsed(by: account) }
  }
}

/// "Push servers" of one account: those its relays name, the one this build suggests, and one to type.
struct PushServersView: View {
  let account: PublicKey
  let app: AppModel
  @State private var address = ""
  @State private var isNoAddress = false
  @FocusState private var isTyping: Bool

  private var push: PushServers { app.alerts.push }

  var body: some View {
    Form {
      Section {
        ForEach(push.offered(to: account)) { offered in
          PushServerLink(
            place: PushServers.Place(server: offered.server, account: account), detail: offered.line, push: push)
        }
        if push.looking.contains(account) {
          HStack(spacing: 10) {
            Text("Asking your relays…")
            ProgressView()
          }
          .foregroundStyle(.secondary)
        } else if !push.hasFound(for: account) {
          Text("None of your relays names a push server.")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("push.noneFound")
        }
      } footer: {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            """
            A push server watches relays for you, and has Apple deliver what is new to this iPhone. Open one to see what \
            it watches and what whoever runs it learns. Nothing is sent before you turn it on.
            """)
          Text("You can use several: each tells you of the relays it watches.")
        }
      }
      Section {
        TextField("push.example.com", text: $address)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.URL)
          .submitLabel(.done)
          .focused($isTyping)
          .onSubmit(add)
          .holdsWriting(!address.isEmpty)
          .accessibilityLabel("Server address")
          .accessibilityIdentifier("push.address")
        Button("Add", action: add)
          .disabled(address.allSatisfy(\.isWhitespace))
          .accessibilityIdentifier("push.add")
        if isNoAddress {
          Label("This is no address of a server.", systemImage: "xmark.octagon")
            .foregroundStyle(.red)
            .accessibilityIdentifier("push.noAddress")
        }
      } header: {
        Text("Another server")
      }
    }
    .navigationTitle("Push servers")
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: address) { isNoAddress = false }
    .task {
      app.alerts.readChoices()
      await push.look(for: account)
    }
  }

  private func add() {
    isTyping = false
    guard let server = push.add(address, for: account) else {
      isNoAddress = true
      return
    }
    address = ""
    Task { await push.read(server) }
  }
}

/// A server with its state for the account.
private struct PushServerLink: View {
  let place: PushServers.Place
  let detail: String
  let push: PushServers
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let page = SettingsPage.pushServer(place)
    NavigationLink(value: page) {
      let isLarge = dynamicTypeSize.isAccessibilitySize
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: push.name(of: place.server))
          if detail != push.name(of: place.server) {
            Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
          }
          if let share = push.share(at: place) {
            Text("Its relays had \(share.seen) of your last \(share.all) notifications")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .accessibilityIdentifier("push.share")
          }
          if isLarge { state }
        }
        Spacer(minLength: 0)
        if !isLarge { state }
      }
    }
    .accessibilityIdentifier(page.identifier)
  }

  @ViewBuilder private var state: some View {
    if push.pages[place.server] == .asking {
      ProgressView()
    } else {
      Text(push.state(at: place).name).foregroundStyle(.secondary)
    }
  }
}

extension PushServers.Offered {
  fileprivate var line: String {
    switch reason {
    case .relays(let relays):
      String(
        localized: "For \(relays.map(\.shownHost).formatted(.list(type: .and, width: .narrow)))",
        comment: "A push server stands beside these relays")
    case .suggested: String(localized: "Suggested by this version of Astrenza")
    // It calls itself what it likes.
    case .own: server.name
    }
  }
}

// MARK: - What the rows say

extension PushServers {
  /// In one or two words.
  enum State {
    case off, on, unsaved, working, stopped, unusable, silent

    var name: LocalizedStringResource {
      switch self {
      case .off: "Off"
      case .on: "On"
      case .unsaved: "Not saved"
      case .working: "Being turned on"
      case .stopped: "Stopped"
      case .unusable: "Not usable"
      case .silent: "No answer"
      }
    }
  }

  func state(at place: Place) -> State {
    let registration = registration(at: place)
    if isWorking(at: place) { return registration?.hasStopped == false ? .unsaved : .working }
    if let registration { return registration.hasStopped ? .stopped : isUnsaved(place) ? .unsaved : .on }
    return switch pages[place.server] {
    case .silent: .silent
    case .unreadable: .unusable
    case .read, .asking, nil:
      [nil, .off].contains(offer(at: place)?.obstacle) || offer(at: place)?.needsYes == true ? .off : .unusable
    }
  }

  /// Of all its servers together.
  func state(of account: PublicKey) -> State {
    let states = used(by: account).map { state(at: Place(server: $0, account: account)) }
    return [.working, .stopped, .unsaved, .on].first(where: states.contains) ?? .off
  }

  /// A relay of the account names one.
  func hasFound(for account: PublicKey) -> Bool { (readRelays[account] ?? []).contains { named[$0] != nil } }
}
