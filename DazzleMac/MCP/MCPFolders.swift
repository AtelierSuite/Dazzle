import Foundation
import Observation

/// The folders the person lets agents open, create and export presentations in.
@MainActor
@Observable
final class MCPFolders {
    private static let defaultsKey = "MCPAuthorizedFolders"

    private(set) var folders: [MCPFolder]
    /// The folders being used. A presentation opened from one holds access of its own.
    @ObservationIgnored private var accessed: [MCPFolder.ID: URL] = [:]
    @ObservationIgnored private var isUsed = false

    init() {
        let saved = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([MCPFolder].self, from: $0) } ?? []
        folders = MCPFolder.distinct(saved.map { ($0, nil as URL?) }).kept.map(\.folder)
    }

    func add(_ url: URL) throws {
        let folder = MCPFolder(path: url.path(percentEncoded: false), bookmark: try url.bookmarkData(options: .withSecurityScope))
        folders = (folders.filter { $0.id != folder.id } + [folder])
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        save()
    }

    func remove(_ folder: MCPFolder) {
        folders.removeAll { $0.id == folder.id }
        accessed.removeValue(forKey: folder.id)?.stopAccessingSecurityScopedResource()
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.defaultsKey)
    }

    /// Folders are only used while the server runs.
    func startAccess() {
        isUsed = true
        _ = reachable()
    }

    func stopAccess() {
        isUsed = false
        accessed.values.forEach { $0.stopAccessingSecurityScopedResource() }
        accessed = [:]
    }

    /// The folders there now. One that was moved, or is on a drive that isn't connected, stays listed, and is looked for again each time.
    func reachable() -> [URL] {
        guard isUsed else { return [] }
        for (id, url) in accessed where !FileManager.default.fileExists(atPath: url.path) {
            url.stopAccessingSecurityScopedResource()
            accessed[id] = nil
        }
        if folders.contains(where: { accessed[$0.id] == nil }) {
            let (kept, dropped) = MCPFolder.distinct(folders.map { folder in
                accessed[folder.id].map { (folder, $0) } ?? find(folder)
            })
            dropped.forEach { $0.stopAccessingSecurityScopedResource() }
            accessed = Dictionary(uniqueKeysWithValues: kept.compactMap { entry in entry.access.map { (entry.folder.id, $0) } })
            let found = kept.map(\.folder)
            if found != folders {
                folders = found
                save()
            }
        }
        return folders.compactMap { accessed[$0.id] }
    }

    private func find(_ folder: MCPFolder) -> (folder: MCPFolder, access: URL?) {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale),
              url.startAccessingSecurityScopedResource() else { return (folder, nil) }
        let found = MCPFolder(path: url.path(percentEncoded: false), bookmark: folder.bookmark)
        guard isStale || found != folder else { return (folder, url) }
        return (MCPFolder(path: found.path, bookmark: (try? url.bookmarkData(options: .withSecurityScope)) ?? folder.bookmark), url)
    }

    func folder(holding url: URL) -> URL? { reachable().first { MCPPath.contains(url, in: [$0]) } }

    /// The file at a path an agent gave, if it's in one of the folders.
    func url(for path: String) throws -> URL {
        if let url = MCPPath.resolve(path), MCPPath.contains(url, in: reachable()) { return url }
        let allowed = folders.isEmpty ? "None are allowed yet." : "Allowed: \(folders.map(\.path).joined(separator: ", "))."
        throw MCPToolError("\(path) isn't in a folder the person has allowed. \(allowed) They can add folders in Dazzle > Settings > MCP.")
    }
}
