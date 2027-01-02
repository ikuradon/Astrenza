import AstrenzaDesign
import SignerCore
import SwiftUI

/// The remote signer over the bottom of a screen: that the user or a relay waits for it, or the page it wants opened. An
/// overlay, so it moves nothing under it, and the app stays usable meanwhile.
struct SignerBanner: View {
  let remote: RemoteSignerModel

  var body: some View {
    if let page = remote.page {
      SignerPageQuestion(page: page) { await remote.answer(page, open: $0) }.id(page)
    } else if remote.isWaiting || remote.relayWaits {
      Banner {
        Text("Waiting for your signer")
      } sign: {
        ProgressView()
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("signer.waiting")
    }
  }
}

extension RemoteSignerModel {
  /// Before anything else a screen says. That a relay waits comes after a problem or a question there, and not in a
  /// sheet, where it would look like the sheet's own work.
  var wantsBanner: Bool { page != nil || isWaiting }
}

extension View {
  /// Over this screen's bottom, above the tab bar; nil: another view of it shows the signer's state. `tellsOfRelays`:
  /// also that a relay waits, on the screens of a tab. The settings are a sheet.
  func signerBanner(_ remote: RemoteSignerModel?, tellsOfRelays: Bool = false) -> some View {
    overlay(alignment: .bottom) {
      if let remote, tellsOfRelays || remote.wantsBanner {
        SignerBanner(remote: remote)
          .overPage()
      }
    }
  }
}

extension View {
  /// The same in a sheet, where it takes room above the keyboard instead of covering what is written.
  func signerInset(_ remote: RemoteSignerModel) -> some View {
    safeAreaInset(edge: .bottom) {
      if remote.wantsBanner {
        SignerBanner(remote: remote)
          .overPage()
      }
    }
  }
}

/// Asks before a page of the signer is opened, with its host: the signer chose it, not this app.
struct SignerPageQuestion: View {
  let page: SignerPage
  let answer: (Bool) async -> Void
  /// The next page's question takes the place of an answered one: a second tap meant for the first must not answer it.
  @State private var takesTaps = false

  var body: some View {
    Banner {
      Text("Your signer wants you to open a page of \(page.host)").accessibilityIdentifier("signer.page")
    } sign: {
      Image(systemName: "key.radiowaves.forward")
    } answers: {
      BannerAnswers { answers }
    }
    .task {
      try? await Task.sleep(for: .milliseconds(500))
      takesTaps = true
    }
  }

  @ViewBuilder private var answers: some View {
    button("Not now", opens: false)
      .accessibilityHint("What waits for the signer is not done")
      .accessibilityIdentifier("signer.page.decline")
    button("Open", opens: true)
      .accessibilityIdentifier("signer.page.open")
  }

  private func button(_ title: LocalizedStringKey, opens: Bool) -> some View {
    Button {
      guard takesTaps else { return }
      Task { await answer(opens) }
      // Over the app, which goes on listening for the answer, and whatever "Links" says: it is no link in a text.
      if opens { WebLinks.system.open(page.url, in: .app) }
    } label: {
      Text(title).lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
    }
    .buttonStyle(.bordered)
    .buttonBorderShape(.capsule)
  }
}
