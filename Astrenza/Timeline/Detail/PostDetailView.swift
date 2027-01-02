import AstrenzaDesign
import NostrKit
import SwiftUI
import TimelineSources

/// A post's detail (spec, "Post detail"): the posts it answers, the post itself, large and in full, and its replies, in
/// the timeline's list. Nothing else keeps the post in its place while others arrive above it: a SwiftUI scroll view
/// moves by what a lazy row turns out to measure (decision 0001).
struct PostDetailView: View {
  let model: PostDetailModel
  @Environment(\.timelineOpenNote) private var openNote

  var body: some View {
    ZStack {
      if !model.rows.rowIDs.isEmpty {
        CollectionTimelineList(source: model.rows, identifier: "post.detail")
      } else if model.problem == nil {
        LatePlanet()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Banner(problem, systemImage: "exclamationmark.triangle").overPage()
          .accessibilityIdentifier("post.problem")
      }
    }
    // Any post here opens its own detail; the one shown is open already.
    .environment(
      \.timelineOpenNote,
      TimelineOpenNote { [source = model.source, openNote] name, hints in
        if !source.isOpened(name) { openNote.handler(name, hints) }
      }
    )
    .presentsReactions(of: model.source)
    .navigationTitle(model.named.address == nil ? "Post" : "Article")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !model.rows.rowIDs.isEmpty { ToolbarItem(placement: .topBarTrailing) { PostReloadButton(model: model) } }
    }
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }
}

/// Loads the conversation again, and is the small planet while relays are asked.
private struct PostReloadButton: View {
  let model: PostDetailModel

  var body: some View {
    let isAsking = model.asking || model.rows.isRefreshing
    let share = isAsking ? LoadingShare(model.rows.pulls?.first.answers) : nil
    Button {
      model.rows.refresh()
    } label: {
      Image(systemName: "arrow.clockwise")
        .opacity(isAsking ? 0 : 1)
        .overlay { if isAsking { LoadingPlanet(size: .small, share: share) } }
    }
    // Not `disabled`: that would dim the planet.
    .allowsHitTesting(!isAsking)
    .accessibilityLabel(isAsking ? "Loading" : "Load again")
    .accessibilityValue(share)
    .accessibilityIdentifier("post.reload")
  }
}
