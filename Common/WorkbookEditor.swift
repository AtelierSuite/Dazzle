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
        VStack(alignment: .leading) {
            Text("Workbook.Title").font(.headline)
            if let workbook {
                TextField("Find.Placeholder", text: $search).textFieldStyle(.roundedBorder)
                if workbook.cells.contains(where: \.acceptsFormula) {
                    Text("Workbook.FormulaHint").font(.caption).foregroundStyle(.secondary)
                }
                List {
                    ForEach(workbook.cells) { cell in
                        if search.isEmpty || "\(cell.sheet) \(cell.address) \(cell.displayValue)".localizedCaseInsensitiveContains(search) {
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
    }
}
