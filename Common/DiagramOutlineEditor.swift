import DazzleEngine
import SwiftUI

struct DiagramOutlineEditor: View {
    @State var draft: DiagramOutline
    let save: (DiagramOutline) -> Void
    let close: () -> Void
    @State private var selection: TextSelection?
    @State private var initial: String?
    @FocusState private var focused: Bool

    private var text: Binding<String> {
        Binding(get: { draft.text }, set: { value in
            let previous = draft.text
            draft.text = value
            if let order = draft.sourceOrder {
                draft.trackChanges(from: previous, order: order)
            }
        })
    }

    private func control(_ action: DiagramOutline.Move, _ label: LocalizedStringKey, _ symbol: String) -> some View {
        Button {
            guard case .selection(let range) = selection?.indices else { return }
            let offset = range.lowerBound.utf16Offset(in: draft.text)
            var changed = draft
            if changed.sourceOrder == nil, let initial { changed.trackChanges(from: initial, order: nil) }
            guard let next = changed.move(action, at: offset) else { return }
            draft = changed
            let start = String.Index(utf16Offset: next.lowerBound, in: draft.text)
            let end = String.Index(utf16Offset: next.upperBound, in: draft.text)
            selection = TextSelection(range: start..<end)
            focused = true
        } label: {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: 36, minHeight: 32)
                .contentShape(Rectangle())
        }
        .help(label)
        .disabled(selection == nil)
    }

    var body: some View {
        #if os(iOS)
        NavigationStack {
            editorContent
                .padding()
                .navigationTitle("Insert.Diagram")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel, action: close)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) {
                            save(draft)
                            close()
                        }
                        .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        #else
        VStack(alignment: .leading, spacing: 12) {
            editorContent
            HStack {
                Spacer()
                Button("Common.Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Common.OK") {
                    save(draft)
                    close()
                }
                .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        #endif
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Insert.Diagram", selection: $draft.layout) {
                ForEach(DiagramOutline.Layout.allCases, id: \.self) { layout in Text(layout.label).tag(layout) }
            }
            Text("Diagram.Help").font(.footnote).foregroundStyle(.secondary)
            HStack {
                control(.up, "CustomShow.MoveUp", "arrow.up")
                control(.down, "CustomShow.MoveDown", "arrow.down")
                control(.outdent, "Format.Outdent", "decrease.indent")
                control(.indent, "Format.Indent", "increase.indent")
            }
            TextEditor(text: text, selection: $selection)
                .font(.body.monospaced())
                .focused($focused)
                .onAppear { initial = draft.text; focused = true }
        }
    }
}
