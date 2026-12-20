import DazzleEngine
import SwiftUI
import UniformTypeIdentifiers

struct ProtectedCopyView: View {
    let data: Data
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var copy: DazzleDocument?
    @State private var exporting = false
    @State private var working = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Open.PasswordField", text: $password)
                    Button("Common.OK") { unlock() }.disabled(working)
                    if working { ProgressView() }
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                } header: { Text("Open.PasswordCopy") }
            }
            .navigationTitle(name)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Common.Cancel") { dismiss() } } }
            .fileExporter(isPresented: $exporting, document: copy, contentType: .openXMLPresentation,
                          defaultFilename: name + " (2)") { result in
                switch result {
                case .success: dismiss()
                case .failure(let error): message = error.localizedDescription
                }
                copy = nil
            }
        }
    }

    private func unlock() {
        working = true
        let input = password
        password = ""
        Task {
            defer { working = false }
            do {
                let original = data
                let presentation = try await Task.detached {
                    try PPTXReader.presentation(from: ProtectedPresentation.open(original, password: input))
                }.value
                copy = DazzleDocument(presentation: presentation)
                exporting = true
            } catch { message = error.localizedDescription }
        }
    }
}
