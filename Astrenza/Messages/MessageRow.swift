import DirectMessages
import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import SwiftUI
import TimelineSources
import UIKit

/// One message of a conversation: the day above the first one of it, in a group who wrote it, the bubble, and under one
/// of the account's own what became of it. Links are to tap; nothing they lead to is loaded here.
struct MessageRow: View {
  let message: ShownMessage
  /// The one above it.
  let before: ShownMessage?
  let model: ConversationModel
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenNote) private var openNote

  private var people: MessagePeople { model.messages.people }
  private var isOwn: Bool { message.author == model.account }
  private var date: Date { Date(timeIntervalSince1970: TimeInterval(message.time)) }

  private var startsDay: Bool {
    guard let before else { return true }
    return !Calendar.current.isDate(date, inSameDayAs: Date(timeIntervalSince1970: TimeInterval(before.time)))
  }

  /// Another one wrote the message above, so the group is told who this is.
  private var namesAuthor: Bool {
    model.conversation.isGroup && !isOwn && (startsDay || before?.author != message.author)
  }

  var body: some View {
    let follows = !startsDay && before?.author == message.author
    VStack(alignment: isOwn ? .trailing : .leading, spacing: 4) {
      if startsDay {
        Text(date, format: .dateTime.weekday(.wide).day().month().year())
          .font(.footnote.weight(.medium))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 10)
          .accessibilityAddTraits(.isHeader)
      }
      if namesAuthor {
        Button {
          openAuthor.handler(message.author)
        } label: {
          Text(verbatim: people.name(of: message.author)).font(.footnote.weight(.semibold)).lineLimit(1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.leading, 12)
        .task(id: message.author) { people.show([message.author]) }
      }
      bubble
      if case .failed(let missed, let why, let nobodyGotIt) = message.delivery {
        notSent(missed, why, nobodyGotIt: nobodyGotIt)
      } else if message.delivery == .waiting {
        Text("Sending…").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("message.waiting")
      }
    }
    .frame(maxWidth: .infinity, alignment: isOwn ? .trailing : .leading)
    .padding(.top, follows ? 3 : 10)
  }

  private var bubble: some View {
    VStack(alignment: .trailing, spacing: 3) {
      text
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.openURL, OpenURLAction(handler: open))
        .task { people.show(mentioned) }
      HStack(spacing: 4) {
        if message.isOld {
          Image(systemName: "lock.open")
          Text("Less private")
        }
        Text(date, format: .dateTime.hour().minute())
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    // Light behind the account's own too: links keep the accent colour, which would not show on it.
    .background(isOwn ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: 18))
    .contextMenu {
      Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
    }
    .padding(isOwn ? .leading : .trailing, dynamicTypeSize.isAccessibilitySize ? 12 : 48)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(spoken)
    .accessibilityIdentifier("message")
  }

  private var runs: [HomeTextRun] { HomeTextRun.runs(of: message.text) }

  /// People the text names.
  private var mentioned: [PublicKey] {
    runs.compactMap { if case .mention(let person) = $0 { person } else { nil } }
  }

  private var text: Text {
    let names = Dictionary(mentioned.map { ($0, people.name(of: $0)) }) { name, _ in name }
    return HomeRichText.text(runs, names: names, style: .body, size: dynamicTypeSize) { _ in nil }
  }

  private var spoken: Text {
    let name = isOwn ? String(localized: "You") : people.name(of: message.author)
    let time = date.formatted(date: .omitted, time: .shortened)
    return message.isOld
      ? Text("\(name): \(message.text), \(time), less private: others can see who wrote to whom and when")
      : Text("\(name): \(message.text), \(time)")
  }

  private func open(_ url: URL) -> OpenURLAction.Result {
    switch HomeTextLink(url) {
    case .web: return .systemAction
    case .author(let key): openAuthor.handler(key)
    case .note(let id): openNote.handler(id)
    case nil: return .discarded
    }
    return .handled
  }

  // MARK: - Not sent

  private func notSent(_ missed: [PublicKey], _ why: MessageFailure, nobodyGotIt: Bool) -> some View {
    let names = missed.prefix(3).map(people.name).formatted(.list(type: .and))
    return VStack(alignment: .trailing, spacing: 0) {
      Label {
        Text(nobodyGotIt ? "Not sent. \(reason(why, names))" : "Not sent to \(names). \(reason(why, names))")
          .multilineTextAlignment(.trailing)
      } icon: {
        Image(systemName: "exclamationmark.circle")
      }
      .font(.footnote)
      .foregroundStyle(.red)
      .accessibilityIdentifier("message.notSent")
      HStack(spacing: 20) {
        Button("Try again") { Task { await model.messages.retry(message.id) } }
          .accessibilityIdentifier("message.retry")
        if nobodyGotIt {
          Button("Delete", role: .destructive) { Task { await model.messages.discard(message.id) } }
            .accessibilityIdentifier("message.delete")
        }
      }
      .buttonStyle(.borderless)
      .font(.footnote.weight(.medium))
      .frame(minHeight: 44)
    }
    .padding(.leading, 48)
    .task(id: missed) { people.show(missed) }
  }

  private func reason(_ why: MessageFailure, _ names: String) -> String {
    switch why {
    case .takesNone: String(localized: "\(names) named no relays for messages, so there is nowhere to send it.")
    case .noAnswer: String(localized: "No relay could say where \(names) takes messages.")
    case .notSigned: String(localized: "It could not be signed with your key.")
    case .refused(let relay?, let words?):
      String(localized: "\(relay.shownHost) says: \(NotSentSection.line(words))")
    case .refused: String(localized: "No relay of \(names) answered.")
    }
  }
}
