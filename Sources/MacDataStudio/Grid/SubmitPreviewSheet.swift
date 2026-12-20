import SwiftUI

/// The exact statements Submit will run, in one transaction.
struct SubmitPreviewSheet: View {
    let statements: [String]
    let submitting: Bool
    let error: String?
    let onCancel: () -> Void
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Submit \(statements.count) statement\(statements.count == 1 ? "" : "s") in one transaction?").font(.headline)
            ReadOnlySQLView(text: statements.map { $0 + ";" }.joined(separator: "\n"))
                .frame(minWidth: 560, minHeight: 220).border(.separator)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if submitting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction).disabled(submitting)
                Button("Submit", action: onSubmit).keyboardShortcut(.defaultAction).disabled(submitting)
            }
        }
        .padding(16)
    }
}
