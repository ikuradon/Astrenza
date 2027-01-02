import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI
import UIKit

/// Connects a remote signer (docs/spec.md, "Signing in"): the code it scans, with the address behind it to copy or to
/// open on this phone, and a field for the signer's own address. It waits until a signer answers or it is closed.
struct SignerConnectView: View {
  @Bindable var model: SignerPairingModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    NavigationStack {
      Form {
        if let page = model.page {
          Section { SignerPageQuestion(page: page) { await model.answer(page, open: $0) }.id(page) }
        }
        if let problem = model.problem {
          Section {
            Label(problem, systemImage: "exclamationmark.triangle")
              .foregroundStyle(.red)
              .accessibilityElement(children: .combine)
              .accessibilityIdentifier("signer.problem")
          }
        }
        if let address = model.address {
          code(address)
        } else {
          Section { EntryStatusCard(String(localized: "Waiting for your signer…")) }
        }
        bunker
      }
      .navigationTitle("Connect a signer")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { dismiss() }
            .accessibilityIdentifier("signer.cancel")
        }
      }
    }
    // Its user is on the way to the signer or back.
    .holdsWriting(true)
    .onAppear { model.start() }
    .onChange(of: scenePhase) { _, phase in
      // Not `inactive`: the Control Centre and a system question interrupt no connection.
      if phase != .inactive { model.moved(toBackground: phase == .background) }
    }
    .onChange(of: model.isDone) { _, isDone in
      if isDone { dismiss() }
    }
    .onChange(of: model.problem) { _, problem in
      if let problem { AccessibilityNotification.Announcement(problem).post() }
    }
  }

  private func code(_ address: String) -> some View {
    Section {
      VStack(spacing: 12) {
        QRCode(text: address)
          .frame(maxWidth: 300)
          .accessibilityElement()
          .accessibilityLabel("Code for your signer")
          .accessibilityAddTraits(.isImage)
          .accessibilityIdentifier("signer.code")
        HStack(spacing: 10) {
          ProgressView()
          Text("Waiting for your signer")
        }
        .accessibilityElement(children: .combine)
        if model.mayHaveMissedAnswer {
          Text("If your signer already agreed, open it again.")
            .font(.callout)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("signer.openAgain")
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 8)
      .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
      Button("Copy the address") { UIPasteboard.general.string = address }
        .accessibilityIdentifier("signer.copy")
      if model.addressForApp != nil {
        Button("Open in the signer on this phone") { model.openApp() }
          .accessibilityIdentifier("signer.open")
      }
    } header: {
      Text("Scan this code with your signer")
    } footer: {
      Text(
        """
        Astrenza and your signer meet on \(model.relays.map(\.shownHost).formatted(.list(type: .and))). Only the two \
        of them can read what they say there. The code is for one connection: show it to nobody else.
        """)
    }
  }

  private var bunker: some View {
    Section {
      // Its secret lets whoever reads it ask the signer.
      SecureField("Address of your signer", text: $model.bunker, prompt: Text(verbatim: "bunker://…"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .submitLabel(.done)
        .onSubmit { model.connect() }
        .privacySensitive()
        .accessibilityIdentifier("signer.bunker")
      Button("Connect") { model.connect() }
        .disabled(model.bunker.allSatisfy(\.isWhitespace) || model.isConnecting)
        .accessibilityIdentifier("signer.connect")
    } header: {
      Text("Or enter its address")
    } footer: {
      Text("Some signers show an address that starts with bunker:// instead.")
    }
  }
}

/// A QR code: black on white with the margin a camera needs around it, in the dark too.
struct QRCode: View {
  let text: String
  @State private var image: CGImage?

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1).interpolation(.none).resizable()
      } else {
        Color.white
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .padding(16)
    .background(.white, in: .rect(cornerRadius: 12))
    .onChange(of: text, initial: true) { image = Self.image(of: text) }
  }

  static func image(of text: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    // The least: the address is long, a screen has no dirt on it, and larger squares are read from further away.
    filter.correctionLevel = "L"
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
  }
}
