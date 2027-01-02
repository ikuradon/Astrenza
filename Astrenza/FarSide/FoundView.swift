import AstrenzaDesign
import SwiftUI
import UIKit

/// "What was found": every surprise as a little picture, and the ones not seen yet as their shadow with a hint.
struct FoundView: View {
  let farSide: FarSide
  @State private var pictures: SurprisePictures
  @ScaledMetric(relativeTo: .caption) private var width = 88.0

  init(farSide: FarSide, account: String) {
    self.farSide = farSide
    _pictures = State(initialValue: SurprisePictures(account: account))
  }

  static func count(_ seen: Int) -> LocalizedStringResource {
    LocalizedStringResource(
      "\(seen) of \(AppSurprise.allCases.count)", comment: "How many of the app's small surprises were seen: 14 of 36")
  }

  var body: some View {
    Form {
      Section {
        VStack(alignment: .leading, spacing: 4) {
          Text(Self.count(farSide.seen.count)).font(.largeTitle.bold()).accessibilityIdentifier("found.count")
          Text("What this iPhone really showed, each in its own place. Playing it here does not count.")
            .font(.role(.detail)).foregroundStyle(.textSecondary)
        }
      }
      .listRowBackground(Color.clear)
      ForEach(AppSurprise.Place.allCases, id: \.self) { place in
        Section {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: width), spacing: 12, alignment: .top)], alignment: .leading,
            spacing: 16
          ) {
            ForEach(place.surprises, id: \.self) { surprise in
              FoundCell(surprise: surprise, isSeen: farSide.seen.contains(surprise), pictures: pictures)
            }
          }
          .padding(.vertical, 8)
        } header: {
          Text(place.title)
        }
      }
    }
    .navigationTitle("What was found")
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct FoundCell: View {
  let surprise: AppSurprise
  let isSeen: Bool
  let pictures: SurprisePictures
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accent) private var accent

  var body: some View {
    let picture = Image(
      uiImage: pictures.picture(of: surprise, isDark: colorScheme == .dark, in: accent, isShape: !isSeen))
    VStack(spacing: 6) {
      ZStack {
        if isSeen {
          picture
        } else {
          picture.renderingMode(.template).foregroundStyle(.quaternary)
          Text(verbatim: "?").font(.title.bold()).foregroundStyle(.textSecondary)
        }
      }
      .frame(width: SurprisePictures.side, height: SurprisePictures.side)
      .background(Color(uiColor: .systemGroupedBackground))
      .clipShape(.rect(cornerRadius: Corner.panel))
      Text(isSeen ? surprise.title : surprise.hint)
        .font(.role(.note))
        .foregroundStyle(isSeen ? Color.primary : .textSecondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isSeen ? Text(surprise.title) : Text("Not found yet"))
    .accessibilityHint(isSeen ? Text(verbatim: "") : Text(surprise.hint))
  }
}
