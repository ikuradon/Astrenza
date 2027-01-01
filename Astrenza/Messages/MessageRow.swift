import DirectMessages
import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import SwiftUI
import Sync
import SyncCore
import TimelineSources
import UIKit

/// One message of a conversation: the day above the first one of it, in a group who wrote it, the bubble, and under one
/// of the account's own what became of it. Links are to tap; nothing they lead to is loaded here.
struct MessageRow: View {
  let message: ShownMessage
  /// The one above it.
  let before: ShownMessage?
  let model: ConversationModel
  @State private var showsAll = false
  @State private var showsEvent = false
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenNote) private var openNote
  @Environment(\.timelineOpenHashtag) private var openHashtag

  private var people: MessagePeople { model.messages.people }
  private var isOwn: Bool { message.author == model.account }
  private var date: Date { Date(written: message.time) }

  private var startsDay: Bool {
    guard let before else { return true }
    return !Calendar.current.isDate(date, inSameDayAs: Date(written: before.time))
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
    let short = MessageText.start(of: message.text)
    return VStack(alignment: .trailing, spacing: 3) {
      VStack(alignment: .trailing, spacing: 3) {
        MessageText(text: short ?? message.text, people: people, open: open)
        if short == nil { time }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(spoken(short ?? message.text))
      .accessibilityIdentifier("message")
      .accessibilityAction(named: "Copy", copy)
      if short != nil {
        Button("Read more") { showsAll = true }
          .buttonStyle(.borderless)
          .font(.subheadline)
          .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
          .accessibilityIdentifier("message.more")
        time.accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    // Light behind the account's own too: links keep the accent colour, which would not show on it.
    .background(isOwn ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: 18))
    .contextMenu { MenuItems { menu } }
    .padding(isOwn ? .leading : .trailing, dynamicTypeSize.isAccessibilitySize ? 12 : 48)
    .sheet(isPresented: $showsAll) {
      WholeMessageView(text: message.text, writer: writer, people: people) { url in
        // What it leads to opens on the stack under the sheet.
        let result = open(url)
        if case .web? = HomeTextLink(url) { return result }
        showsAll = false
        return result
      }
    }
    .sheet(isPresented: $showsEvent) { MessageEventView(message: message, model: model) }
    .makesWay { (showsAll, showsEvent) = (false, false) }
  }

  private var menu: [[PostMenuItem]] {
    let copies = PostMenuItem(title: String(localized: "Copy"), symbol: "doc.on.doc", perform: copy)
    let event = PostMenuItem.showEvent { showsEvent = true }
    return [
      [copies], PostMenuItem.links(TextLink.all(in: HomeTextRun.runs(of: message.text))), event.map { [$0] } ?? [],
    ]
    .filter { !$0.isEmpty }
  }

  private var time: some View {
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

  private func copy() { UIPasteboard.general.string = message.text }

  private var writer: String { isOwn ? String(localized: "You") : people.name(of: message.author) }

  private func spoken(_ text: String) -> Text {
    let time = date.formatted(date: .omitted, time: .shortened)
    return message.isOld
      ? Text("\(writer): \(text), \(time), less private: others can see who wrote to whom and when")
      : Text("\(writer): \(text), \(time)")
  }

  private func open(_ url: URL) -> OpenURLAction.Result {
    switch HomeTextLink(url) {
    case .web(let page): WebLinks.open(page)
    case .author(let key): openAuthor.handler(key)
    case .note(let post, let hints): openNote.handler(post, hints)
    case .hashtag(let tag): openHashtag.handler(tag)
    case nil: return .discarded
    }
    return .handled
  }

  // MARK: - Not sent

  private func notSent(_ missed: [PublicKey], _ why: MessageFailure, nobodyGotIt: Bool) -> some View {
    let names = missed.prefix(3).map {
      String(
        localized: "person.addressed", defaultValue: "\(people.name(of: $0))",
        comment: "A person, or each of several, in a sentence about who got a message: さん follows the name in Japanese")
    }
    .formatted(.list(type: .and))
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
    case .takesNone where model.messages.session.settings.mode == .ownRelays:
      String(localized: "Your relays do not know where \(names) takes messages, and no other relay is asked.")
    case .takesNone: String(localized: "\(names) named no relays for messages, so there is nowhere to send it.")
    case .noAnswer: String(localized: "No relay could say where \(names) takes messages.")
    case .notSigned where model.messages.session.writer.signing == .remote:
      String(localized: "Your signer did not allow it, or did not answer.")
    case .notSigned: String(localized: "It could not be signed with your key.")
    case .refused(let relay?, let words?):
      switch UnsentReason(words) {
      case .notReached, .noAnswer: String(localized: "No relay of \(names) answered.")
      case .said(let words): String(localized: "\(relay.shownHost) says: \(NotSentSection.line(words))")
      case let own: "\(relay.shownHost): \(own.text)"
      }
    case .refused: String(localized: "No relay of \(names) answered.")
    }
  }
}
