import SwiftUI
import UIKit

extension StoragePart {
  var title: LocalizedStringKey {
    switch self {
    case .posts: "Posts"
    case .profilesAndLists: "Profiles and lists"
    case .pictures: "Pictures"
    case .messages: "Messages"
    case .other: "Other"
    case .unused: "Empty space in the files"
    }
  }

  var color: Color {
    switch self {
    case .posts: PartColor.blue
    case .profilesAndLists: PartColor.orange
    case .pictures: PartColor.green
    case .messages: PartColor.yellow
    case .other: PartColor.gray
    case .unused: Color(uiColor: .systemGray4)
    }
  }
}
