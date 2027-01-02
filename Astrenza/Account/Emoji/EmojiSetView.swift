import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI

/// A set of custom emoji by anybody (docs/spec.md, "Custom emoji"): who made it, all of its emoji, and the button that
/// puts it on the account's list or takes it off.
struct EmojiSetView: View {
  let address: EmojiSetAddress
  let writer: AccountWriter
  let people: MessagePeople
  /// Nil until the store said what it has.
  @State private var found: AccountEmoji.Found?
  @State private var pictures = AccountPictures(atMost: 400)
  @Environment(\.dynamicTypeSize) private var textSize

  private var model: EmojiListModel { writer.emojiList }
  private var emoji: AccountEmoji { writer.emoji }

  /// What tells that the store may have another answer.
  private struct Reading: Hashable {
    let arrivals: Int
    let isAsking: Bool
  }

  var body: some View {
    let (set, isAdded) = (found?.set, model.has(address.set))
    let remark = set == nil ? nil : model.sets.first { $0.address == address.set }.flatMap(emoji.remark)
    List {
      Section("Made by") {
        ListedPersonRow(person: address.set.pubkey, people: people, identifier: "emojiSet.maker")
      }
      if remark != nil || model.canWrite && (set != nil || isAdded) {
        Section {
          if model.canWrite { changeButton(isAdded: isAdded) }
        } note: {
          if let remark { Text(verbatim: remark).accessibilityIdentifier("emojiSet.remark") }
        }
      }
      if let set, !set.emoji.isEmpty {
        Section("\(set.emoji.count) emoji") {
          ForEach(rows(of: set.emoji), id: \.first) { row in
            EmojiGridRow(emoji: row, columns: columns, pictures: pictures)
          }
          .listRowSeparator(.hidden)
        }
      } else if let found {
        Section {
          Text(verbatim: set == nil ? emoji.remark(onMissing: address.set, isDeleted: found == .deleted) : Self.hasNone)
            .foregroundStyle(.textSecondary)
            .accessibilityIdentifier("emojiSet.state")
        }
      }
    }
    .saysWhatEmojiNeed(model)
    .navigationTitle(Text(verbatim: EmojiSetRow.title(set?.title ?? EmojiSet.title(of: address.set))))
    .navigationBarTitleDisplayMode(.inline)
    .task(id: Reading(arrivals: emoji.arrivals, isAsking: emoji.asking.contains(address.set))) {
      if let now = await emoji.found(address.set), !Task.isCancelled { found = now }
    }
    .task {
      // Whether the account has it, before the button says so.
      await emoji.readLists()
      await emoji.look(for: address.set, hints: address.hints)
    }
  }

  static var hasNone: String { String(localized: "This set has no emoji that can be shown.") }

  private func changeButton(isAdded: Bool) -> some View {
    let isChanging = model.isChanging(address.set)
    return Button {
      Task { await model.change(isAdded ? .leave(address.set) : .add(address.set, relay: nil)) }
    } label: {
      HStack {
        Label(isAdded ? "Remove set" : "Add set", systemImage: isAdded ? "minus.circle" : "plus.circle")
        Spacer(minLength: 0)
        if isChanging { ProgressView() }
      }
    }
    .disabled(isChanging)
    .accessibilityIdentifier(isAdded ? "emojiSet.remove" : "emojiSet.add")
  }

  // MARK: The emoji

  private var columns: Int { textSize.isAccessibilitySize ? 2 : 4 }

  private func rows(of emoji: [ReactionEmoji]) -> [[ReactionEmoji]] {
    stride(from: 0, to: emoji.count, by: columns).map { Array(emoji[$0..<min($0 + columns, emoji.count)]) }
  }
}

/// Emoji beside each other with their names. A row of its own, as in the sheet to choose one: a set may have a thousand.
private struct EmojiGridRow: View {
  let emoji: [ReactionEmoji]
  let columns: Int
  let pictures: AccountPictures

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      ForEach(emoji) { emoji in
        VStack(spacing: 4) {
          EmojiPicture(emoji: emoji, pictures: pictures).lineLimit(1).frame(minHeight: 36)
          Text(verbatim: emoji.spoken)
            .font(.role(.note))
            .foregroundStyle(.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(emoji.spoken)
        .accessibilityIdentifier("emojiSet.emoji")
      }
      ForEach(emoji.count..<max(columns, emoji.count), id: \.self) { _ in
        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
      }
    }
  }
}

/// The same over the tabs, from a reaction.
struct EmojiSetSheet: View {
  let address: EmojiSetAddress
  let writer: AccountWriter
  let people: MessagePeople
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      EmojiSetView(address: address, writer: writer, people: people)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("emojiSet.close")
          }
        }
    }
    .signerInset(writer.remote)
    .presentationDetents([.medium, .large])
  }
}

extension View {
  /// Shows the set of emoji a reaction is from.
  func presentsEmojiSets(of writer: AccountWriter, people: MessagePeople) -> some View {
    sheet(item: Bindable(writer).showingEmojiSet, onDismiss: writer.sheetClosed) {
      EmojiSetSheet(address: $0, writer: writer, people: people)
    }
  }
}
