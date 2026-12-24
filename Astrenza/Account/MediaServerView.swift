import MediaServerCore
import NostrKit
import Resolvers
import SwiftUI

/// "Preview server" in the settings (docs/spec.md, "Preview server"): the server small copies of all pictures and the
/// link previews come from, for an account that only reads too. No server is suggested, since whoever runs one sees what
/// this phone looks at.
struct MediaServerView: View {
  let model: MediaServerModel

  var body: some View {
    Form {
      if let server = model.status.server {
        MediaServerSection(model: model, server: server)
        if let person = model.notLetIn { MediaServerAccessSection(model: model, person: person) }
        MediaServerLoadingSections(model: model)
        if let usage = model.usage { MediaServerUsageSections(usage: usage) }
        DisconnectMediaServerSection(model: model)
      } else {
        ConnectMediaServerSection(model: model)
      }
    }
    .navigationTitle("Preview server")
    .navigationBarTitleDisplayMode(.inline)
    .signerBanner(model.writer.remote)
    .task { await model.ask() }
  }
}

/// The settings' way to it, with what is wrong.
struct MediaServerLink: View {
  let model: MediaServerModel

  var body: some View {
    NavigationLink {
      MediaServerView(model: model)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text("Preview server")
        if let trouble = model.trouble {
          Text(trouble.line).font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("settings.mediaServer.trouble")
        }
      }
    }
    .accessibilityIdentifier("settings.mediaServer")
  }
}

extension MediaServerModel {
  fileprivate func isAccount(_ person: PublicKey) -> Bool { person == writer.account }
}

// MARK: - Without a server

private struct ConnectMediaServerSection: View {
  let model: MediaServerModel
  @State private var address = ""
  @FocusState private var isTyping: Bool

  var body: some View {
    Section {
      TextField("pictures.example.com", text: $address)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .submitLabel(.done)
        .focused($isTyping)
        .onSubmit(connect)
        .accessibilityLabel("Server address")
        .accessibilityIdentifier("mediaServer.address")
      Button(action: connect) {
        HStack(spacing: 10) {
          Text(model.isAsking ? "Asking the server…" : "Connect")
          if model.isAsking { ProgressView() }
        }
      }
      .disabled(address.allSatisfy(\.isWhitespace) || model.isAsking)
      .accessibilityIdentifier("mediaServer.connect")
      MediaServerProblem(model: model)
    } header: {
      Text("Server address")
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        Text(
          """
          A preview server hands this phone small pictures and link previews for your lists. They load faster, use \
          less data, and come on mobile data without a tap.
          """)
        Text("Use one of your own or of somebody you trust: Astrenza suggests none. \(MediaServerPrivacy.sentence)")
      }
    }
    .onChange(of: address) { model.problem = nil }
  }

  private func connect() {
    isTyping = false
    Task { await model.connect(to: address) }
  }
}

private enum MediaServerPrivacy {
  static let sentence = String(
    localized: "Whoever runs the server can see which pictures and links this phone asks for, and when.")
}

private struct MediaServerProblem: View {
  let model: MediaServerModel

  var body: some View {
    if let problem = model.problem {
      Label(problem, systemImage: "xmark.octagon")
        .foregroundStyle(.red)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mediaServer.problem")
    }
  }
}

// MARK: - With one

private struct MediaServerSection: View {
  let model: MediaServerModel
  let server: MediaServerAddress

  var body: some View {
    Section {
      LabeledContent("Address") { Text(verbatim: server.name) }
        .accessibilityIdentifier("mediaServer.name")
      switch model.said {
      case .answered(let status):
        LabeledContent("It knows you as") {
          Text(model.isAccount(status.person) ? "Your account" : "This phone")
        }
        .accessibilityIdentifier("mediaServer.person")
        if status.isAllowed {
          if let trouble = model.trouble, trouble == .fails {
            // It answers this page, and hands over nothing else.
            Label(String(localized: trouble.line), systemImage: "exclamationmark.triangle")
              .accessibilityElement(children: .combine)
              .accessibilityIdentifier("mediaServer.said")
          } else {
            LabeledContent("Pictures and link previews") { Text("Come through it") }
              .accessibilityIdentifier("mediaServer.allowed")
          }
          if let until = status.until {
            LabeledContent("Allowed until") { Text(Self.lastDay(before: until)) }
              .accessibilityIdentifier("mediaServer.until")
          }
        }
      case .refused, .notSetUp, .unavailable, .notPublic, .notAPictureServer:
        if let words = model.said?.words {
          Label(words, systemImage: "exclamationmark.triangle")
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("mediaServer.said")
        }
      case nil:
        EmptyView()
      }
      if model.said?.isGood != true {
        Button {
          Task { await model.ask() }
        } label: {
          HStack(spacing: 10) {
            Text(model.isAsking ? "Asking the server…" : "Ask again")
            if model.isAsking { ProgressView() }
          }
        }
        .disabled(model.isAsking)
        .accessibilityIdentifier("mediaServer.ask")
      }
    } header: {
      Text("Server")
    } footer: {
      Text(MediaServerPrivacy.sentence)
    }
  }

  /// `until` is the first second after the last day, as the server counts days.
  static func lastDay(before until: Int64) -> String {
    var style = Date.FormatStyle(date: .long, time: .omitted)
    style.timeZone = .gmt
    return Date(timeIntervalSince1970: TimeInterval(until - 1)).formatted(style)
  }
}

extension MediaServerCheck {
  fileprivate var isGood: Bool { if case .answered(let status) = self { status.isAllowed } else { false } }
}

/// What to do when the server does not let this phone in.
private struct MediaServerAccessSection: View {
  let model: MediaServerModel
  let person: PublicKey
  @State private var isCopied = false

  var body: some View {
    Section {
      if hasEnded, !model.writer.canWrite {
        Text("This account cannot sign here any more. Disconnect, and connect again with this phone's key.")
          .accessibilityIdentifier("mediaServer.cannotSign")
      } else if model.isAccount(person) {
        Text("The server knows your account now. Ask whoever runs it to let your account in.")
          .accessibilityIdentifier("mediaServer.waits")
      } else {
        if model.writer.canWrite { signIn }
        // With an account that signed in, the server does not look at the phone's key.
        if !hasEnded, let key = model.phoneKey {
          Button {
            UIPasteboard.general.string = key
            isCopied = true
          } label: {
            HStack {
              Text("Copy this phone's key")
              if isCopied {
                Spacer(minLength: 8)
                Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("Copied")
              }
            }
          }
          .accessibilityIdentifier("mediaServer.copyKey")
        }
      }
    } header: {
      Text(hasEnded ? "Sign in again" : "Not let in yet")
    } footer: {
      if !model.isAccount(person) {
        VStack(alignment: .leading, spacing: 8) {
          if model.writer.canWrite {
            Text("Signing in asks your account for one signature, once.")
          }
          if !hasEnded {
            Text(
              "Send this phone's key to whoever runs the server, who puts it on the list. It is no secret.")
          }
        }
      }
    }
  }

  private var hasEnded: Bool { model.said == .refused(.signIn) }

  @ViewBuilder private var signIn: some View {
    Button {
      model.signIn()
    } label: {
      HStack(spacing: 10) {
        Text(model.isSigningIn ? "Signing in…" : "Sign in with your account")
        if model.isSigningIn { ProgressView() }
      }
    }
    .disabled(model.isSigningIn)
    .accessibilityIdentifier("mediaServer.signIn")
    if model.isSigningIn {
      Button("Cancel", role: .cancel) { model.cancelSignIn() }
        .accessibilityIdentifier("mediaServer.cancel")
    }
  }
}

/// How strongly, what happens without the server, and a try.
private struct MediaServerLoadingSections: View {
  let model: MediaServerModel

  var body: some View {
    Section {
      strength("On Wi-Fi", \.strengthOnWiFi).accessibilityIdentifier("mediaServer.wifi")
      strength("On mobile data", \.strengthOnMobileData).accessibilityIdentifier("mediaServer.mobileData")
      Button {
        Task { await model.weigh() }
      } label: {
        HStack(spacing: 10) {
          Text("Try it with a picture")
          if model.weight == .asking { ProgressView() }
        }
      }
      .disabled(model.weight == .asking || model.said?.isGood != true)
      .accessibilityIdentifier("mediaServer.try")
      if let result {
        Text(result).foregroundStyle(.secondary).accessibilityIdentifier("mediaServer.weight")
      }
    } header: {
      Text("How small pictures get")
    } footer: {
      Text("Smaller ones use less data and show less detail. Full screen loads the original from its own site.")
    }
    Section {
      Toggle(
        "When the server fails, load from the original site",
        isOn: Binding(get: { model.settings.asksSite }, set: { asks in model.change { $0.asksSite = asks } })
      )
      .accessibilityIdentifier("mediaServer.asksSite")
    } footer: {
      Text(
        """
        By itself on Wi-Fi only. On mobile data a picture or link that failed has a button to load it. The site then \
        sees this phone's IP address.
        """)
    }
  }

  private func strength(
    _ title: LocalizedStringKey, _ setting: WritableKeyPath<MediaServerSettings, MediaServerStrength>
  ) -> some View {
    Picker(
      title,
      selection: Binding(
        get: { model.settings[keyPath: setting] }, set: { new in model.change { $0[keyPath: setting] = new } })
    ) {
      ForEach(MediaServerStrength.allCases, id: \.self) { Text($0.name).tag($0) }
    }
  }

  private var result: String? {
    switch model.weight {
    case .known(let copy, let original):
      String(localized: "\(MediaServerUsageSections.size(copy)) instead of \(MediaServerUsageSections.size(original))")
    case .noPicture: String(localized: "This device has no post with a picture yet.")
    case .notHandedOver: String(localized: "The server handed over none of the newest pictures. Try again later.")
    case .asking, nil: nil
    }
  }
}

extension MediaServerStrength {
  fileprivate var name: LocalizedStringKey {
    switch self {
    case .strongest: "Smallest"
    case .strong: "Small"
    case .medium: "Medium"
    case .light: "Detailed"
    case .lightest: "Most detailed"
    }
  }
}

private struct DisconnectMediaServerSection: View {
  let model: MediaServerModel
  @State private var asks = false

  var body: some View {
    Section {
      Button("Disconnect", role: .destructive) { asks = true }
        .accessibilityIdentifier("mediaServer.disconnect")
        .confirmationDialog("Disconnect the preview server?", isPresented: $asks, titleVisibility: .visible) {
          Button("Disconnect", role: .destructive) { model.disconnect() }
        } message: {
          Text(
            """
            Your sign-in and this phone's key for it are deleted from this device. Pictures and link previews then \
            load from their own sites.
            """
          )
        }
      MediaServerProblem(model: model)
    }
  }
}

// MARK: - Home

/// Home's one line about the server, until it is put away. It leads to the settings of the server.
struct MediaServerBanner: View {
  let model: MediaServerModel
  let trouble: MediaServerModel.Trouble

  var body: some View {
    HStack(spacing: 8) {
      NavigationLink {
        MediaServerView(model: model)
      } label: {
        Label {
          // Whole at the largest sizes too, without covering what is being read.
          Text(trouble.line).lineLimit(3).minimumScaleFactor(0.5)
        } icon: {
          Image(systemName: "photo.badge.exclamationmark")
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .tint(.primary)
      .accessibilityIdentifier("home.mediaServer")
      Button {
        model.readLine()
      } label: {
        Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(minWidth: 32, minHeight: 32)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .accessibilityLabel("Put away")
      .accessibilityIdentifier("home.mediaServer.close")
    }
    .bottomBannerStyle()
  }
}
