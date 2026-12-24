import SwiftUI

struct AttributionsSettingsPane: View {
    private static let packages = [
        "MCP Swift SDK", "swift-asn1", "swift-atomics", "swift-collections", "swift-crypto", "swift-log", "swift-nio", "swift-system", "Yams",
    ]

    @Environment(\.openURL) private var openURL
    @State private var selection: String? = packages.first

    private var license: String {
        guard let url = Bundle.main.url(forResource: selection, withExtension: "txt") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                List(Self.packages, id: \.self, selection: $selection) { Text(verbatim: $0) }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .background(.fill.quinary, in: .rect(cornerRadius: 10))
                    .frame(width: 200)
                ScrollView {
                    Text(verbatim: license)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .id(selection)
                .background(.fill.quinary, in: .rect(cornerRadius: 10))
            }
            Button {
                openURL(AppDelegate.sourceCode)
            } label: {
                Label { Text(verbatim: "GitHub") } icon: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
            }
        }
        .padding(20)
        .frame(width: 680, height: 440)
    }
}
