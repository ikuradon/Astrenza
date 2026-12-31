import SwiftUI
import UIKit

/// One entry of a post's menus. The timelines and a post's detail show them as a menu of UIKit's, the lists SwiftUI draws
/// (`ListedPost`) as one of SwiftUI's (`PostMenuButtons`).
struct PostMenuItem {
  let title: String
  let symbol: String
  var isDestructive = false
  /// It opens these instead of doing something.
  var children: [PostMenuItem] = []
  /// What is to be known before one of the children is chosen: it stands over them.
  var note: String?
  var perform: @MainActor () -> Void = {}

  /// The groups as UIKit shows them, a line between two.
  @MainActor static func menu(_ groups: [[PostMenuItem]]) -> UIMenu {
    UIMenu(
      children: groups.map { group in
        UIMenu(options: .displayInline, children: group.map(\.element))
      })
  }

  @MainActor private var element: UIMenuElement {
    let image = UIImage(systemName: symbol)
    guard children.isEmpty else {
      let choices = children.map(\.element)
      return UIMenu(
        title: title, image: image,
        children: note.map { [UIMenu(title: $0, options: .displayInline, children: choices)] } ?? choices)
    }
    return UIAction(title: title, image: image, attributes: isDestructive ? .destructive : []) { _ in perform() }
  }
}

/// The groups of a menu as SwiftUI shows them. Asked for when the menu opens, not with every row.
struct MenuItems: View {
  let groups: () -> [[PostMenuItem]]

  init(_ groups: @escaping () -> [[PostMenuItem]]) { self.groups = groups }

  var body: some View {
    ForEach(Array(groups().enumerated()), id: \.offset) { _, group in Section { items(group) } }
  }

  /// By their place: two accounts may have one name.
  private func items(_ items: [PostMenuItem]) -> some View {
    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
      if item.children.isEmpty {
        Button(item.title, systemImage: item.symbol, role: item.isDestructive ? .destructive : nil) { item.perform() }
      } else {
        Menu(item.title, systemImage: item.symbol) {
          Section(item.note ?? "") {
            ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
              Button(child.title, systemImage: child.symbol) { child.perform() }
            }
          }
        }
      }
    }
  }
}
