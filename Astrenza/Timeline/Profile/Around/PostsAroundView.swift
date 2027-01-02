import Foundation
import SwiftUI
import TimelineSources

/// What somebody wrote around a moment (docs/spec.md, "Posts around a moment"). The model lives and runs with the tabs,
/// as a pushed profile's does (`ProfileView`).
struct PostsAroundView: View {
  let model: PostsAroundModel

  var body: some View {
    Group {
      if let source = model.source {
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
      } else {
        LatePlanet()
      }
    }
    .composesOverList(problem: model.problem, identifier: "around")
    .aroundTitle("Posts by \(model.name)", model.moment)
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }
}

/// Home around a moment, over whatever led there.
struct HomeAroundView: View {
  let model: HomeTimelineModel
  let second: Int64

  var body: some View {
    BesideHome(model: model, identifier: "homeAround").aroundTitle("Home", second)
  }
}

extension View {
  /// The moment stands in the title alone: nothing in the list is marked.
  fileprivate func aroundTitle(_ title: LocalizedStringKey, _ second: Int64) -> some View {
    let date = Date(timeIntervalSince1970: TimeInterval(second))
    return navigationTitle(title)
      .navigationSubtitle(Text(date, format: .dateTime.year().month().day().hour().minute()))
      .navigationBarTitleDisplayMode(.inline)
  }
}
