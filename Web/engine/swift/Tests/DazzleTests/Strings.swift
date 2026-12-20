import DazzleEngine
import Foundation

func loadWebTestStrings() throws {
    guard PortableStrings.table.isEmpty else { return }
    let data = try Data(contentsOf: URL(fileURLWithPath: "/strings/app-en.json"))
    PortableStrings.load(try JSONDecoder().decode([String: String].self, from: data))
}
