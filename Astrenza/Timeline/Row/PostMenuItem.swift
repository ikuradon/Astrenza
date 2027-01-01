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
  /// Why it cannot be chosen: it is grey, with this under it.
  var refusal: String?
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
    let attributes: UIMenuElement.Attributes = refusal != nil ? .disabled : isDestructive ? .destructive : []
    return UIAction(title: title, subtitle: refusal, image: image, attributes: attributes) { _ in perform() }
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
        button(item)
      } else {
        Menu(item.title, systemImage: item.symbol) {
          Section(item.note ?? "") {
            ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
              button(child)
            }
          }
        }
      }
    }
  }

  private func button(_ item: PostMenuItem) -> some View {
    Button(role: item.isDestructive ? .destructive : nil) {
      item.perform()
    } label: {
      Label(item.title, systemImage: item.symbol)
      if let refusal = item.refusal { Text(verbatim: refusal) }
    }
    .disabled(item.refusal != nil)
  }
}
