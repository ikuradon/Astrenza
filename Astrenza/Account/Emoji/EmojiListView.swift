import Compose
import HomeTimeline
import NostrKit
import SwiftUI

/// The account's custom emoji (docs/spec.md, "Custom emoji"): the sets it has, in the order every app offers them in,
/// those that were not found included, and the emoji it has by themselves.
struct EmojiListView: View {
  let writer: AccountWriter
  let people: MessagePeople
  let open: (EmojiSetAddress) -> Void
  @State private var pictures = AccountPictures(atMost: 400)
  @State private var editMode = EditMode.inactive
  @Environment(\.scenePhase) private var scenePhase

  private var model: EmojiListModel { writer.emojiList }
  private var emoji: AccountEmoji { writer.emoji }

  var body: some View {
    let (sets, own) = (model.sets, model.own)
    List {
      Section {
        if !own.isEmpty {
          NavigationLink(value: SettingsPage.ownEmoji) {
            VStack(alignment: .leading, spacing: 4) {
              Text("Single emoji")
              Text("\(own.count) emoji").font(.footnote).foregroundStyle(.secondary)
              FirstEmoji(emoji: own, pictures: pictures)
            }
          }
          .accessibilityIdentifier("emoji.own")
        }
        if emoji.lists.hasPrivatePart {
          Label("Private emoji from other apps are not shown.", systemImage: "lock")
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
        ListState(emoji: emoji, isEmpty: sets.isEmpty && own.isEmpty)
      } footer: {
        EmojiCount(emoji: emoji)
      }
      if !sets.isEmpty {
        Section {
          ForEach(sets) { set in
            NavigationLink(value: SettingsPage.emojiSet(EmojiSetAddress(set: set.address))) {
              EmojiSetRow(set: set, emoji: emoji, people: people, pictures: pictures)
            }
            .accessibilityIdentifier("emoji.set")
          }
          .onMove(perform: model.canWrite ? { move(sets, from: $0, to: $1) } : nil)
          .onDelete(perform: model.canWrite ? { leave(sets, at: $0) } : nil)
        } header: {
          Text("Sets")
        } footer: {
          Text("Everybody can see which sets and emoji you have. Apps offer them in this order.")
        }
      }
      if model.canWrite { EmojiSetField(open: open) }
    }
    .toolbar {
      if model.canWrite, !sets.isEmpty || editMode.isEditing {
        ToolbarItem(placement: .primaryAction) { EditButton().accessibilityIdentifier("emoji.edit") }
      }
    }
    .environment(\.editMode, $editMode)
    .onChange(of: editMode.isEditing) { _, isOn in Task { await model.edits(isOn) } }
    // What was put into order would be lost with the app.
    .onChange(of: scenePhase) { _, phase in if phase == .background { editMode = .inactive } }
    .onDisappear {
      editMode = .inactive
      Task { await model.edits(false) }
    }
    .saysWhatEmojiNeed(model)
    .navigationTitle("Custom emoji")
    .navigationBarTitleDisplayMode(.inline)
    .task { await emoji.open() }
  }

  private func move(_ sets: [EmojiLists.Named], from places: IndexSet, to place: Int) {
    var order = sets.map(\.address)
    order.move(fromOffsets: places, toOffset: place)
    Task { [order] in await model.change(.order(order)) }
  }

  private func leave(_ sets: [EmojiLists.Named], at places: IndexSet) {
    let left = places.map { sets[$0].address }
    Task { for set in left { await model.change(.leave(set)) } }
  }
}

/// That the relays are being asked for the list, or that not all of them answered, as under the lists of people.
private struct ListState: View {
  let emoji: AccountEmoji
  let isEmpty: Bool

  var body: some View {
    if emoji.isAskingForList {
      HStack(spacing: 8) {
        LoadingPlanet(size: .small).accessibilityHidden(true)
        Text("Asking your relays").foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
    } else if isEmpty {
      Text("No custom emoji yet").foregroundStyle(.secondary).accessibilityIdentifier("emoji.empty")
    }
    if !emoji.isAskingForList, emoji.isUnsure {
      Text("Not every relay answered. A set may be missing here.")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("emoji.unsure")
    }
  }
}

/// How many the account has and since when it lists them, to be compared with another app, and what is missing of them.
struct EmojiCount: View {
  let emoji: AccountEmoji

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      count.accessibilityIdentifier("emoji.count")
      if emoji.notFound > 0 {
        Text("\(emoji.notFound) sets were not found").accessibilityIdentifier("emoji.notFound")
      }
    }
  }

  private var count: Text? {
    let lists = emoji.lists
    guard let time = lists.listedAt else { return nil }
    let day = Date(timeIntervalSince1970: TimeInterval(time)).formatted(date: .numeric, time: .omitted)
    if lists.setCount > 0 { return Text("\(lists.setCount) sets, \(lists.emojiCount) emoji, list of \(day)") }
    return lists.emojiCount > 0 ? Text("\(lists.emojiCount) emoji, list of \(day)") : Text("List of \(day)")
  }
}

/// The address of a set by anybody. It opens the set, with its emoji and the button to add it.
private struct EmojiSetField: View {
  let open: (EmojiSetAddress) -> Void
  @State private var text = ""
  @FocusState private var isTyping: Bool
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    let layout =
      textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    Section("Add a set") {
      KeylessField(text: $text) {
        layout {
          TextField("Address: naddr1…", text: $text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .submitLabel(.go)
            .onSubmit(openTyped)
            .focused($isTyping)
            .holdsWriting(!text.isEmpty)
            .accessibilityLabel("Address of an emoji set")
            .accessibilityIdentifier("emoji.address")
          Button("Open", action: openTyped)
            .buttonStyle(.borderless)
            .disabled(EmojiSetAddress(typed: text) == nil)
            .accessibilityIdentifier("emoji.open")
        }
      }
      if !text.isEmpty, EmojiSetAddress(typed: text) == nil {
        Text("This is not the address of an emoji set. One begins with “naddr1”.")
          .font(.footnote)
          .foregroundStyle(.red)
          .accessibilityIdentifier("emoji.address.problem")
      }
    }
  }

  private func openTyped() {
    guard let address = EmojiSetAddress(typed: text) else { return }
    text = ""
    // Else the keyboard comes back with this page and lies over the sets.
    isTyping = false
    open(address)
  }
}

/// The emoji of the list that are in no set.
struct OwnEmojiView: View {
  let writer: AccountWriter
  @State private var pictures = AccountPictures(atMost: 400)

  private var model: EmojiListModel { writer.emojiList }

  var body: some View {
    let own = model.own
    List {
      ForEach(own) { emoji in
        HStack(spacing: 12) {
          EmojiPicture(emoji: emoji, pictures: pictures)
          Text(verbatim: emoji.spoken).lineLimit(1).truncationMode(.middle)
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(emoji.spoken)
        .accessibilityIdentifier("emoji.single")
      }
      .onDelete(perform: model.canWrite ? { remove(own, at: $0) } : nil)
    }
    .overlay {
      if own.isEmpty { Text("No custom emoji yet").foregroundStyle(.secondary) }
    }
    .toolbar {
      if model.canWrite, !own.isEmpty { ToolbarItem(placement: .primaryAction) { EditButton() } }
    }
    .saysWhatEmojiNeed(model)
    .navigationTitle("Single emoji")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func remove(_ own: [ReactionEmoji], at places: IndexSet) {
    let pictures = places.compactMap { own[$0].custom?.imageURL }
    Task { for picture in pictures { await model.change(.remove(picture: picture)) } }
  }
}
