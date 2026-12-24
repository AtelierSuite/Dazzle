import Foundation

/// A folder the person lets agents use, with a bookmark that finds it again.
struct MCPFolder: Codable, Equatable, Identifiable {
    let path: String
    let bookmark: Data

    var id: String { path }

    /// Open panels end a folder's path with a slash, and bookmarks don't.
    init(path: String, bookmark: Data) {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        self.path = path
        self.bookmark = bookmark
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(path: try values.decode(String.self, forKey: .path), bookmark: try values.decode(Data.self, forKey: .bookmark))
    }

    /// One entry per path, in order. An entry that was found is kept over one that wasn't.
    static func distinct<Access>(_ entries: [(folder: MCPFolder, access: Access?)]) -> (kept: [(folder: MCPFolder, access: Access?)], dropped: [Access]) {
        var kept: [String: (folder: MCPFolder, access: Access?)] = [:]
        var dropped: [Access] = []
        for entry in entries.filter({ $0.access != nil }) + entries.filter({ $0.access == nil }) {
            if kept[entry.folder.path] == nil { kept[entry.folder.path] = entry } else if let access = entry.access { dropped.append(access) }
        }
        return (kept.values.sorted { $0.folder.path.localizedStandardCompare($1.folder.path) == .orderedAscending }, dropped)
    }
}
