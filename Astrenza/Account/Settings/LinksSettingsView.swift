import AstrenzaDesign
import HomeTimeline
import SwiftUI
import TimelineSources
import UIKit

/// "Links": where a tap on a web link leads, everywhere in the app, and which site shows a post on the web (`WebLinks`).
struct LinksSettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    ScrollViewReader { proxy in
      Form {
        Section {
          Picker("Open links", selection: $preferences.linkPlace) {
            Text("In Astrenza").tag(LinkPlace.app)
            Text("In the default browser").tag(LinkPlace.browser)
          }
          .accessibilityIdentifier("settings.linkPlace")
        } note: {
          Text("A long press on a post opens its links the other way, or copies them.")
        }
        // The default browser gets no link that belongs to an app: iOS sees to that itself.
        if preferences.linkPlace == .app {
          Section {
            Toggle("Open links in their apps", isOn: $preferences.linksOpenTheirApps)
              .accessibilityIdentifier("settings.linksOpenTheirApps")
          } note: {
            Text("A link that belongs to an app on this iPhone opens there, every other one in Astrenza.")
          }
        }
        WebPagesSection(preferences: preferences, scroll: proxy)
      }
    }
    .navigationTitle("Links")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// The sites "Open in browser" leads to. There is no Save: each letter of an address of one's own is kept.
private struct WebPagesSection: View {
  @Bindable var preferences: AppPreferences
  let scroll: ScrollViewProxy

  var body: some View {
    Section {
      WebPagesChoice(
        title: "Posts", code: "nevent1", field: "Address of the site for posts",
        identifier: "settings.postPages", pages: $preferences.postPages, scroll: scroll)
      WebPagesChoice(
        title: "Articles", code: "naddr1", field: "Address of the site for articles",
        identifier: "settings.articlePages", pages: $preferences.articlePages, scroll: scroll)
    } header: {
      Text("Where \"Open in browser\" leads")
    } note: {
      VStack(alignment: .leading, spacing: 8) {
        Text(
          """
          "Open in browser" and "Read the article" open these sites. Whoever runs a site can see which posts you open \
          there.
          """)
        if [preferences.postPages, preferences.articlePages].contains(where: { $0.viewer == .own }) {
          // An argument: in the text itself it would be taken for a placeholder.
          Text("The post's address goes to the end, or where \("%s") stands.")
        }
      }
    }
  }
}

/// One of the two choices, with the field for an address of one's own under it.
private struct WebPagesChoice: View {
  let title: LocalizedStringKey
  /// How the codes begin that open there.
  let code: String
  /// What VoiceOver calls the field.
  let field: LocalizedStringKey
  let identifier: String
  @Binding var pages: WebPages
  let scroll: ScrollViewProxy
  /// "Custom" was chosen just now, so the field comes with the keyboard.
  @State private var isNew = false

  var body: some View {
    let choice = Binding(
      get: { pages.viewer }, set: { (pages.viewer, isNew) = ($0, $0 == .own && pages.viewer != .own) })
    Picker(title, selection: choice) {
      ForEach(WebViewer.allCases, id: \.self) { Text(verbatim: $0.name ?? String(localized: "Custom")) }
    }
    .accessibilityIdentifier(identifier)
    // With large text the field can be below the screen, where the list makes no row that could take the keyboard.
    .onChange(of: isNew) { if isNew { bringUp() } }
    if pages.viewer == .own {
      OwnSiteField(
        code: code, label: field, identifier: place, address: $pages.address, isNew: $isNew, bringUp: bringUp
      )
      .id(place)
    }
  }

  private var place: String { "\(identifier).address" }

  private func bringUp() { withAnimation(Motion.move.animation) { scroll.scrollTo(place) } }
}

/// The address of a site of one's own, and what it opens, new at every letter.
private struct OwnSiteField: View {
  let code: String
  let label: LocalizedStringKey
  let identifier: String
  @Binding var address: String
  @Binding var isNew: Bool
  /// Scrolls to it. iOS itself keeps only the text above the keyboard, and not the line under it.
  let bringUp: () -> Void
  /// What stands in the field: what could be a private key is not kept as the address, not even for a moment.
  @State private var typed: String
  @FocusState private var isTyping: Bool

  init(
    code: String, label: LocalizedStringKey, identifier: String, address: Binding<String>, isNew: Binding<Bool>,
    bringUp: @escaping () -> Void
  ) {
    (self.code, self.label, self.identifier, self.bringUp) = (code, label, identifier, bringUp)
    (_address, _isNew, _typed) = (address, isNew, State(initialValue: address.wrappedValue))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      KeylessField(text: $typed, instead: address) {
        TextField("example.com", text: $typed)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.URL)
          .submitLabel(.done)
          .focused($isTyping)
          .holdsWriting(isTyping)
          .accessibilityLabel(label)
          .accessibilityIdentifier(identifier)
      }
      whatOpens
    }
    .onChange(of: typed) { if !SearchTerm.refusesToKeep(typed) { address = typed } }
    .onAppear {
      if isNew { (isTyping, isNew) = (true, false) }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
      if isTyping { bringUp() }
    }
    // A longer line.
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: { _ in
      if isTyping { bringUp() }
    }
  }

  /// Verbatim: `Text` would make a link of an address in its own text.
  @ViewBuilder private var whatOpens: some View {
    let untilThen = String(localized: "Until then njump.me opens.")
    // A made-up code, of which only the beginning is shown.
    let sample = code + "qqqqqqqq"
    if let page = WebPages.own(typed, of: sample) {
      let shown = page.absoluteString.replacing(sample, with: "\(code)…")
      Text(verbatim: String(localized: "Opens \(shown)", comment: "The address of a page that is opened"))
        .font(.role(.note))
        .foregroundStyle(.textSecondary)
    } else if typed.allSatisfy(\.isWhitespace) {
      Text(verbatim: untilThen).font(.role(.note)).foregroundStyle(.textSecondary)
    } else {
      SettingsNotice(
        Sentences.joined(String(localized: "Enter a whole address that starts with https://."), untilThen))
    }
  }
}
