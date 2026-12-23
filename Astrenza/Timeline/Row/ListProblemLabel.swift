import SwiftUI

/// What went wrong, over the bottom of a list, whose rows it does not move.
struct ListProblemLabel: View {
  let problem: String

  init(_ problem: String) { self.problem = problem }

  var body: some View {
    Label(problem, systemImage: "exclamationmark.triangle")
      .font(.callout)
      .lineLimit(2)
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.thickMaterial, in: .rect(cornerRadius: 12))
      .padding(.horizontal, 12)
      .padding(.bottom, 8)
  }
}
