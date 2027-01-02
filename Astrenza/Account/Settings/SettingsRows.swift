import AstrenzaDesign
import SwiftUI

/// What every row of the settings that leads somewhere shows: a symbol, its name, and below it a line when something is
/// wrong there or was not saved.
struct SettingsLabel: View {
  let title: LocalizedStringKey
  let symbol: String
  let notice: String?

  init(_ title: LocalizedStringKey, systemImage symbol: String, notice: String? = nil) {
    self.title = title
    self.symbol = symbol
    self.notice = notice
  }

  var body: some View {
    Label {
      VStack(alignment: .leading, spacing: 2) {
        // The colour itself: in a button, the primary style is the tint.
        Text(title).foregroundStyle(Color.primary)
        if let notice { SettingsNotice(notice) }
      }
    } icon: {
      Image(systemName: symbol).foregroundStyle(.tint)
    }
  }
}

/// The line itself.
struct SettingsNotice: View {
  let text: String

  init(_ text: String) { self.text = text }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.warningSign).accessibilityHidden(true)
      Text(verbatim: text).foregroundStyle(.textSecondary)
    }
    .font(.role(.note))
  }
}

/// A row that leads to a page, with what is chosen there at its end when that is short.
struct SettingsLink<Value: View>: View {
  let page: SettingsPage
  let label: SettingsLabel
  let value: Value

  init(
    _ page: SettingsPage, _ title: LocalizedStringKey, systemImage symbol: String, notice: String? = nil,
    @ViewBuilder value: () -> Value = { EmptyView() }
  ) {
    self.page = page
    label = SettingsLabel(title, systemImage: symbol, notice: notice)
    self.value = value()
  }

  var body: some View {
    NavigationLink(value: page) {
      HStack {
        label
        Spacer(minLength: 0)
        value
      }
    }
    .accessibilityIdentifier(page.identifier)
  }
}
