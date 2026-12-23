import SwiftUI

extension View {
  /// What an account's writer shows over its tabs: the composer, and an alert for what a tap could not write. The key is
  /// asked for again whenever the app comes to the front.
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
      .sheet(item: $writer.composing) { ComposerView(writer: writer, place: $0.place) }
      .alert(
        writer.problem?.title ?? "", isPresented: hasProblem, presenting: writer.problem,
        actions: { problem in
          if problem == .readOnly { Button("Open Settings", action: openSettings) }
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
