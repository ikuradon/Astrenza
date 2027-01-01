import NostrKit
import RelayCore
import SwiftUI
import SyncCore

/// Which list a new timeline shows: one of the account's, which the form asks for, or anybody's by its address.
struct TimelineListChoice: View {
  let model: PeopleListsModel?
  @Binding var chosen: TimelineSubject?
  @State private var address = ""

  var body: some View {
    if let model {
      ForEach(model.lists) { list in
        let isChosen = chosen == .list(list.address)
        Button {
          (chosen, address) = (.list(list.address), "")
        } label: {
          HStack {
            ListLines(list: list)
            Spacer()
            Image(systemName: "checkmark").foregroundStyle(.tint).opacity(isChosen ? 1 : 0).accessibilityHidden(true)
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("timelines.list.own")
      }
      ListsState(model: model)
    }
    TimelineFormField(
      name: "list", label: String(localized: "Address of a list"),
      prompt: String(localized: "Or an address: naddr1…"), text: $address,
      problem: address.isEmpty || Self.list(address) != nil
        ? nil : String(localized: "This is not the address of a list. One begins with “naddr1”.")
    )
    .onChange(of: address) { _, new in if !new.isEmpty { chosen = Self.list(new) } }
  }

  /// With the relays the address names, where a list may be that its owner's do not have.
  static func list(_ address: String) -> TimelineSubject? {
    let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case .naddr(let pointer)? = NostrURI.entity(typed: text), PeopleList.isList(pointer.coordinate) else {
      return nil
    }
    return .list(pointer.coordinate, hints: hints(of: pointer))
  }

  nonisolated static func hints(of pointer: AddressPointer) -> [RelayURL] {
    var hints: [RelayURL] = []
    for relay in pointer.relays.compactMap(RelayURL.init(normalizing:)).compactMap(PostFilter.usable)
    where hints.count < hintLimit && !hints.contains(relay) {
      hints.append(relay)
    }
    return hints
  }

  /// Anybody can write any number of them into an address.
  private nonisolated static let hintLimit = 3
}
