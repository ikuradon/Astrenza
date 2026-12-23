import SwiftUI

extension View {
  /// Hands the account's writer to everything in this view, and shows over its tabs what it opens or has to say: the
  /// composer, the profile's editor and the zap sheet, an alert for what a tap could not write, the questions about a
  /// post and the share sheet. Once for the whole account: a row's cell is used again, and a question must not go with
  /// it. The key is asked for again whenever the app comes to the front.
  func presentsWriting(of writer: AccountWriter, openSettings: @escaping () -> Void) -> some View {
    modifier(WritingPresentation(writer: writer, openSettings: openSettings))
  }
}

private struct WritingPresentation: ViewModifier {
  @Bindable var writer: AccountWriter
  let openSettings: () -> Void
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .environment(\.accountWriter, writer)
      .modifier(PostQuestions(writer: writer))
      .sheet(item: $writer.composing, onDismiss: writer.sheetClosed) { ComposerView(writer: writer, place: $0.place) }
      .sheet(isPresented: $writer.isEditingProfile, onDismiss: writer.sheetClosed) { ProfileEditorView(writer: writer) }
      .sheet(item: $writer.zapping, onDismiss: writer.zapSheetClosed) { ZapView(writer: writer, subject: $0) }
      .alert(
        writer.problem?.title ?? "", isPresented: hasProblem, presenting: writer.problem,
        actions: { problem in
          if problem.isForSettings { Button("Open Settings", action: openSettings) }
          Button("OK", role: .cancel) {}
        },
        message: { Text($0.message) }
      )
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { Task { await writer.appBecameActive() } }
      }
  }

  private var hasProblem: Binding<Bool> {
    Binding(get: { writer.problem != nil }, set: { if !$0 { writer.problem = nil } })
  }
}
