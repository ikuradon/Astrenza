import AstrenzaDesign
import Compose
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The sheet a new message begins with: one field, and the people it finds.
struct NewMessageView: View {
  let messages: MessagesModel
  let open: (Conversation) -> Void
  @State private var model: NewMessageModel
  @FocusState private var isWriting: Bool
  @Environment(\.dismiss) private var dismiss

  init(messages: MessagesModel, open: @escaping (Conversation) -> Void) {
    self.messages = messages
    self.open = open
    _model = State(initialValue: NewMessageModel(messages: messages))
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          TextField("To", text: $model.text, prompt: Text("Name, npub or address"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .focused($isWriting)
            .onSubmit(lookUp)
            .accessibilityIdentifier("newMessage.to")
          if let problem = model.problem {
            ProblemLine(problem)
              .accessibilityIdentifier("newMessage.problem")
          }
          if model.isAddress {
            Button(action: lookUp) {
              HStack {
                Text("Look up this person")
                Spacer()
                if model.isLookingUp { ProgressView() }
              }
            }
            .disabled(model.isLookingUp)
            .accessibilityIdentifier("newMessage.lookUp")
          }
        }
        Section {
          ForEach(model.found) { person in
            Button {
              choose(person.key)
            } label: {
              NewMessagePerson(person: person, people: messages.people)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("newMessage.person")
          }
        } note: {
          Text("People you follow or have messages with. Anybody else is found by their npub or address.")
        }
      }
      .navigationTitle("New message")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
    }
    .holdsWriting(!model.text.isEmpty)
    .task { await model.open() }
    .onAppear { isWriting = true }
    .onDisappear(perform: model.close)
  }

  private func lookUp() {
    Task { if let person = await model.lookUp() { choose(person) } }
  }

  private func choose(_ person: PublicKey) {
    dismiss()
    open(Conversation([person], without: messages.session.account))
  }
}

private struct NewMessagePerson: View {
  let person: NewMessageModel.Person
  let people: MessagePeople
  @ScaledMetric(relativeTo: .body) private var size = 40.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    HStack(spacing: 12) {
      HomeAvatarCircle(
        author: person.key, profile: person.profile, picturesReady: 0, size: min(size, 64), pictures: people.pictures
      )
      .task(id: person.key) { people.show([person.key]) }
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: NotSentSection.line(person.profile.name ?? ""))
          .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        // Anybody can take a name: the key says whose it is.
        Text(verbatim: HomeKeyLabel.short(person.key)).font(.role(.key)).foregroundStyle(.textSecondary)
      }
      Spacer(minLength: 0)
    }
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
  }
}
