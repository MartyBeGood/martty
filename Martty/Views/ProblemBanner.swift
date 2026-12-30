import SwiftUI

/// The app's current problems (config errors, Ghostty diagnostics, hc failures), each with a dismiss button.
struct ProblemBanner: View {
    let problems: [AppModel.Problem]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(problems) { problem in
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(problem.message)
                        .textSelection(.enabled)
                        .keepsWindowStill()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        problem.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.yellow.opacity(0.15))
    }
}
