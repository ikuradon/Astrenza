import SwiftUI

extension View {
  /// Hands the account's writer to everything in this view, and shows over its tabs what it opens or has to say: the
  /// composer, the profile's editor, the emoji and the zap sheet, an alert for what a tap could not write, the questions about a
  /// post and the share sheet. Once for the whole account: a row's cell is used again, and a question must not go with
  /// it. The key is asked for again whenever the app comes to the front.
  ///
  /// `isCovered`: the settings are open over it, which have `WritingDialogs` of their own.
  func presentsWriting(
    of writer: AccountWriter, isCovered: Bool, openSettings: @escaping (SettingsPage) -> Void
  ) -> some View {
    modifier(WritingPresentation(writer: writer, isCovered: isCovered, openSettings: openSettings))
  }
}

extension AccountWriter {
  /// Closes all that is shown below, for a post that a notification opens. Only while nothing is being written.
  func closeSheets() {
    (composing, isEditingProfile, zapping, lists.choosing) = (nil, false, nil, nil)
    (showingRelays, showingEvent, choosingEmoji, reacting) = (nil, nil, nil, nil)
    (sharing, translating, reposting, deleting, discarding, mutes.notice) = (nil, nil, nil, nil, nil, nil)
    (unfollowing, naming, showingEmojiSet, fan.isShowingDrafts) = (nil, nil, nil, false)
  }
}

private struct WritingPresentation: ViewModifier {
  @Bindable var writer: AccountWriter
  let isCovered: Bool
  let openSettings: (SettingsPage) -> Void
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .environment(\.accountWriter, writer)
      .modifier(WritingDialogs(writer: writer, isCovered: isCovered, openSettings: openSettings))
      .modifier(ComposeWaysPresentation(writer: writer))
      .sheet(item: $writer.composing, onDismiss: writer.sheetClosed) { request in
        ComposerView(
          writer: writer, place: request.place, mentioning: request.person, picksFrom: request.source)
      }
      .sheet(isPresented: editsProfile, onDismiss: writer.sheetClosed) { ProfileEditorView(writer: writer) }
      .sheet(item: $writer.showingRelays, onDismiss: writer.sheetClosed) { PostRelaysView(post: $0.id, writer: writer) }
      .sheet(item: $writer.showingEvent, onDismiss: writer.sheetClosed) { EventView(request: $0, writer: writer) }
      .sheet(item: $writer.choosingEmoji, onDismiss: writer.sheetClosed) { request in
        EmojiPicker(
          emoji: writer.emoji, activity: writer.activity, post: request.id, petnames: writer.petnames.names
        ) { emoji in
          // It stays open: the next may be tapped.
          Task { await writer.toggleReaction(to: request.id, with: emoji) }
        }
      }
      .sheet(item: Bindable(writer.lists).choosing, onDismiss: writer.sheetClosed) { person in
        AddToListView(model: writer.lists, person: person)
      }
      .sheet(item: $writer.naming, onDismiss: writer.sheetClosed) { PetnameView(person: $0, writer: writer) }
      .sheet(item: $writer.zapping, onDismiss: writer.zapSheetClosed) { ZapView(writer: writer, subject: $0) }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { Task { await writer.appBecameActive() } }
      }
  }

  /// The settings have a button for it too, and show it themselves.
  private var editsProfile: Binding<Bool> {
    Binding(get: { !isCovered && writer.isEditingProfile }, set: { writer.isEditingProfile = $0 })
  }
}

/// The questions about a post, and what a tap could not write. Once over the tabs and once over the settings: nothing
/// under an open sheet can show over it.
struct WritingDialogs: ViewModifier {
  let writer: AccountWriter
  var isCovered = false
  /// Nil in the settings.
  var openSettings: ((SettingsPage) -> Void)?

  func body(content: Content) -> some View {
    content
      .modifier(PostQuestions(writer: writer, isCovered: isCovered))
      .alert(
        writer.problem?.title ?? "", isPresented: hasProblem, presenting: writer.problem,
        actions: { problem in
          if let page = problem.settingsPage, let openSettings { Button("Open Settings") { openSettings(page) } }
          Button("OK", role: .cancel) {}
        },
        message: { Text($0.message) }
      )
  }

  private var hasProblem: Binding<Bool> {
    Binding(get: { !isCovered && writer.problem != nil }, set: { if !$0 { writer.problem = nil } })
  }
}
