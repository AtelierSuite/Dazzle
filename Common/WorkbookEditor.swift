import DazzleEngine
import SwiftUI

struct WorkbookEditor: View {
    let workbook: EmbeddedWorkbook?
    let save: ([Int: String]) -> Bool
    let close: () -> Void
    @State private var changes: [Int: String] = [:]
    @State private var failed = false
    @State private var search = ""

    var body: some View {
        #if os(iOS)
        NavigationStack {
            Group {
                if let workbook {
                    List {
                        if failed {
                            Section {
                                Text("Workbook.Invalid").foregroundStyle(.red)
                            }
                        }
                        Section {
                            ForEach(workbook.cells) { cell in
                                if matches(cell) {
                                    cellRow(cell)
                                }
                            }
                        } header: {
                            if workbook.cells.contains(where: \.acceptsFormula) {
                                Text("Workbook.FormulaHint")
                            }
                        }
                    }
                    .searchable(text: $search, prompt: "Find.Placeholder")
                } else {
                    Text("Workbook.Unavailable")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Workbook.Title")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel, action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        if save(changes) { close() } else { failed = true }
                    }
                    .disabled(changes.isEmpty)
                }
            }
        }
        #else
        VStack(alignment: .leading) {
            Text("Workbook.Title").font(.headline)
            if let workbook {
                TextField("Find.Placeholder", text: $search).textFieldStyle(.roundedBorder)
                if workbook.cells.contains(where: \.acceptsFormula) {
                    Text("Workbook.FormulaHint").font(.caption).foregroundStyle(.secondary)
                }
                List {
                    ForEach(workbook.cells) { cell in
                        if matches(cell) {
                            cellRow(cell)
                        }
                    }
                }
            } else {
                Text("Workbook.Unavailable")
            }
            if failed { Text("Workbook.Invalid").foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Common.Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Common.OK") {
                    if save(changes) { close() } else { failed = true }
                }.disabled(changes.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding()
        #endif
    }

    private func matches(_ cell: EmbeddedWorkbook.Cell) -> Bool {
        search.isEmpty || "\(cell.sheet) \(cell.address) \(cell.displayValue)".localizedCaseInsensitiveContains(search)
    }

    private func cellRow(_ cell: EmbeddedWorkbook.Cell) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(verbatim: cell.sheet + "!" + cell.address).font(.caption.monospaced())
                if !cell.readOnly, changes[cell.id] == nil, let result = cell.cachedResult {
                    Text(verbatim: result).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.frame(minWidth: 110, alignment: .leading)
            if cell.readOnly {
                Image(systemName: "lock")
                Text(verbatim: cell.displayValue).textSelection(.enabled)
            } else {
                TextField(cell.address, text: Binding(
                    get: { changes[cell.id] ?? cell.value },
                    set: { changes[cell.id] = $0 == cell.value ? nil : $0 }
                )).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            }
        }
    }
}
