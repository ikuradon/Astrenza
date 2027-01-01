import NostrKit
import SwiftUI

/// What a list is called and how many people it names, with a lock when some of them only its owner's apps can read.
struct ListLines: View {
  let list: PeopleList

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: list.shownTitle).foregroundStyle(.primary)
      HStack(spacing: 4) {
        Text("\(list.people.count) people")
        if list.hasPrivatePart { Image(systemName: "lock.fill").imageScale(.small).accessibilityLabel("Private") }
      }
      .font(.footnote)
      .foregroundStyle(.secondary)
    }
    .multilineTextAlignment(.leading)
  }

  /// Said where a list is chosen or shown that has more people than the app can.
  static var hidesPeople: String { String(localized: "Private people on this list are not shown.") }
}

/// Under the lists: that the relays are being asked, or that not all of them answered.
struct ListsState: View {
  let model: PeopleListsModel

  var body: some View {
    if model.isAsking {
      HStack(spacing: 8) {
        LoadingPlanet(size: .small).accessibilityHidden(true)
        Text("Asking your relays").foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
    } else if model.lists.isEmpty {
      Text("No lists yet").foregroundStyle(.secondary).accessibilityIdentifier("lists.empty")
    }
    if !model.isAsking, model.isUnsure {
      Text("Not every relay answered. A list may be missing here.")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("lists.unsure")
    }
  }
}

/// The name of a new list, with its button; one above the other at an accessibility text size.
struct NewListField: View {
  let model: PeopleListsModel
  /// Who is on it from the start.
  var people: [PublicKey] = []
  @State private var title = ""
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    let layout =
      textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    KeylessField(text: $title) {
      layout {
        TextField("Name of a new list", text: $title)
          .submitLabel(.done)
          .onSubmit(make)
          .holdsWriting(!title.isEmpty)
          .accessibilityIdentifier("lists.new")
        if model.isMaking {
          ProgressView()
        } else {
          Button("Create", action: make)
            .buttonStyle(.borderless)
            .disabled(PeopleListsModel.title(title) == nil)
            .accessibilityIdentifier("lists.make")
        }
      }
    }
    .disabled(model.isMaking)
  }

  private func make() {
    Task { if await model.make(titled: title, with: people) { title = "" } }
  }
}

extension View {
  /// Why a change was not written, and what the signer wants, over the bottom of a screen with lists.
  func saysWhatListsNeed(_ model: PeopleListsModel) -> some View {
    saysProblem(model.problem, as: "lists.problem").modifier(SignerInset(remote: model.remote))
  }

  /// Why a change was not written, over the bottom of the screen it was made on.
  func saysProblem(_ problem: WriteProblem?, as identifier: String) -> some View {
    safeAreaInset(edge: .bottom) {
      if let problem {
        BottomBanner(problem.message, systemImage: "exclamationmark.triangle")
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
          .accessibilityIdentifier(identifier)
      }
    }
  }
}

private struct SignerInset: ViewModifier {
  let remote: RemoteSignerModel?

  func body(content: Content) -> some View {
    if let remote { content.signerInset(remote) } else { content }
  }
}
