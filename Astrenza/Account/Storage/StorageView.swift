import NostrKit
import SwiftUI

/// What takes how much room on this device, how long it is kept, and how to get room back (docs/spec.md, "Storage").
struct StorageView: View {
  let app: AppModel
  let model: StorageModel
  @State private var asksForPictures = false

  var body: some View {
    Form {
      if model.accounts == nil {
        Section { ProgressView("Adding up…").frame(maxWidth: .infinity) }
      } else {
        partsSection
        picturesSection
        postsSection
        freeSection
        accountsSection
      }
    }
    .navigationTitle("Storage")
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.read() }
    // Alerts, not dialogs out of a row: the row may be scrolled away by the time everything was counted.
    .alert(
      "Delete old posts?", isPresented: Bindable(model).isAsking, presenting: model.question
    ) { question in
      Button("Delete", role: .destructive) { Task { await model.delete(question) } }
      Button("Cancel", role: .cancel) {}
    } message: { question in
      Text(verbatim: question.message)
    }
    .alert("Delete all pictures?", isPresented: $asksForPictures) {
      Button("Delete", role: .destructive) { Task { await model.deletePictures() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("They are loaded again when a post shows them.")
    }
  }

  // MARK: - The parts

  private var parts: [(part: StoragePart, bytes: Int64)] {
    StoragePart.allCases.map { ($0, model.bytes(of: $0)) }
      // Hardly any room is no news, nor is what rounding left over.
      .filter { part, bytes in
        switch part {
        case .unused: bytes >= AccountStorage.worthIt
        case .other: bytes >= 1_000
        case .posts, .profilesAndLists, .pictures, .messages: true
        }
      }
  }

  private var partsSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 10) {
        Text(verbatim: Self.size(model.total)).font(.title2.bold())
          .accessibilityLabel(Text("\(Self.size(model.total)) in all"))
          .accessibilityIdentifier("storage.total")
        StorageBar(parts: parts)
      }
      .padding(.vertical, 4)
      ForEach(parts, id: \.part) { part, bytes in
        StoragePartRow(color: part.color, title: Text(part.title), value: Text(verbatim: Self.size(bytes)))
        // Beside the pictures, where they would be looked for.
        if part == .pictures {
          StoragePartRow(color: nil, title: Text("Videos"), value: Text("Not kept"))
        }
      }
    } footer: {
      Text("Posts, lists and messages share one file for each account, so the size of each is about right, not exact.")
    }
  }

  // MARK: - Pictures

  private var picturesSection: some View {
    Section {
      Picker("At most", selection: choice(\.pictureBytes) { await model.limitPictures(bytes: $0) }) {
        ForEach(StorageLimits.pictureSizes, id: \.self) { Text(verbatim: Self.size(Int64($0))).tag($0) }
      }
      .accessibilityIdentifier("storage.pictureSize")
      Picker("Keep pictures", selection: choice(\.pictureDays) { await model.limitPictures(days: $0) }) {
        ForEach(StorageLimits.pictureAges, id: \.self) { days in
          Text(verbatim: Self.age(days)).tag(days)
        }
      }
      .accessibilityIdentifier("storage.pictureAge")
      Button("Delete pictures", role: .destructive) { asksForPictures = true }
        .disabled(model.work != nil || model.pictures == 0)
        .accessibilityIdentifier("storage.deletePictures")
    } header: {
      Text("Pictures")
    } footer: {
      Text(
        """
        The time counts from when a picture was last seen. When there is no room left, those not seen for the longest \
        time go first.
        """)
    }
  }

  // MARK: - Posts

  private var postsSection: some View {
    Section {
      Picker("Keep posts", selection: choice(\.postDays) { await model.keepPosts(days: $0) }) {
        ForEach(StorageLimits.postAges, id: \.self) { days in
          Text(verbatim: Self.age(days)).tag(days)
        }
      }
      .disabled(model.work != nil)
      .accessibilityIdentifier("storage.postAge")
    } header: {
      Text("Posts")
    } footer: {
      if model.limits.postDays == 0 {
        Text("Nothing is deleted for its age.")
      } else {
        Text(
          """
          Older posts, reposts, reactions and zaps are deleted from this device once a day. What you wrote, answered or \
          reacted to, what mentions you, and everything newer than where you stopped reading stays. So do messages, \
          profiles, lists and drafts.
          """)
      }
    }
  }

  // MARK: - Free up space

  private var freeSection: some View {
    Section {
      if let work = model.work {
        HStack(spacing: 12) {
          ProgressView()
          Text(verbatim: work.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storage.work")
      } else {
        Button("Free up space") { Task { await model.freeUpSpace() } }
          .accessibilityIdentifier("storage.freeUp")
      }
      if let outcome = model.outcome {
        Text(verbatim: outcome.text)
          .accessibilityIdentifier("storage.outcome")
      }
    } footer: {
      Text(verbatim: freeFooter)
    }
  }

  private var freeFooter: String {
    let old = model.old
    return Sentences.joined(
      !old.isEmpty
        ? String(
          localized:
            "\(old.posts) posts, reposts, reactions and zaps are past their time, about \(Self.size(old.bytes)).")
        : "",
      String(localized: "Deletes what is over the limits above and makes the files smaller. This can take a minute."))
  }

  // MARK: - Accounts

  private var accountsSection: some View {
    Section("Accounts") {
      ForEach(model.accounts ?? []) { account in
        VStack(alignment: .leading, spacing: 4) {
          LabeledContent {
            Text(verbatim: Self.size(account.bytes))
          } label: {
            Text(verbatim: app.accounts.first { $0.account == account.account }?.title ?? "")
          }
          if let held = account.held {
            Text(verbatim: held).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storage.account")
      }
    }
  }

  // MARK: - Words

  nonisolated static func size(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false))
  }

  nonisolated static func age(_ days: Int) -> String {
    switch days {
    case 0: String(localized: "For ever")
    case 7: String(localized: "7 days")
    case 30: String(localized: "30 days")
    case 90: String(localized: "90 days")
    default: String(localized: "1 year")
    }
  }

  /// A limit as the page shows it, changed by what the model makes of the choice.
  private func choice(
    _ limit: KeyPath<StorageLimits, Int> & Sendable, _ choose: @escaping @MainActor (Int) async -> Void
  ) -> Binding<Int> {
    Binding(get: { model.limits[keyPath: limit] }, set: { chosen in Task { await choose(chosen) } })
  }
}

/// A part of the bar by name, with its size.
private struct StoragePartRow: View {
  /// Nil: it is not in the bar.
  let color: Color?
  let title: Text
  let value: Text
  @ScaledMetric private var side: CGFloat = 12

  var body: some View {
    LabeledContent {
      value
    } label: {
      HStack(spacing: 10) {
        RoundedRectangle(cornerRadius: 3).fill(color ?? .clear).frame(width: side, height: side)
          .accessibilityHidden(true)
        title
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("storage.part")
  }
}

extension StorageModel {
  /// The question is open.
  var isAsking: Bool {
    get { question != nil }
    set { if !newValue { question = nil } }
  }
}

extension StorageModel.Question {
  var message: String {
    let (count, size, age) = (count, StorageView.size(bytes), StorageView.age(days))
    return Sentences.joined(
      String(
        localized: """
          \(count) posts, reposts, reactions and zaps are older than \(age). They take about \(size) and are deleted \
          from this device now.
          """),
      String(localized: "What gets older than that later is deleted once a day."))
  }
}

extension StorageModel.Work {
  var text: String {
    switch self {
    case .counting: String(localized: "Counting…")
    case .deletingPictures: String(localized: "Deleting pictures…")
    case .deletingPosts(0): String(localized: "Deleting old posts…")
    case .deletingPosts(let count): String(localized: "Deleting old posts, \(count) so far…")
    case .makingRoom: String(localized: "Making the files smaller…")
    }
  }
}

extension StorageModel.Outcome {
  var text: String {
    var sentences: [String] = []
    if deleted > 0 { sentences.append(String(localized: "\(deleted) old posts were deleted.")) }
    if freed > 0 {
      sentences.append(String(localized: "\(StorageView.size(freed)) are free again."))
    } else if deleted == 0, needsRoom == nil, !isIncomplete {
      sentences.append(String(localized: "There was nothing to free up."))
    }
    if let needsRoom {
      sentences.append(
        String(
          localized: "To make the files smaller, this device needs \(StorageView.size(needsRoom)) of free space first.")
      )
    }
    if isIncomplete { sentences.append(String(localized: "Not everything could be cleaned now. Try again later.")) }
    return Sentences.joined(sentences)
  }
}

extension StorageModel.AccountUse {
  /// Why older posts of the account stay; nil: none does for its reading place.
  fileprivate var held: String? {
    if use.old.isHeldWhole {
      return String(localized: "No post is deleted here: where you stopped reading is not known.")
    }
    guard let since = use.old.heldSince else { return nil }
    let day = Date(timeIntervalSince1970: TimeInterval(since)).formatted(date: .abbreviated, time: .omitted)
    return String(localized: "Posts since \(day) stay: a timeline is open there, or you stopped reading there.")
  }
}
