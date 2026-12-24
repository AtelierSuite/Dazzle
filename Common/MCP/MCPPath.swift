import Foundation

enum MCPPath {
    /// Where a path really leads, with links followed, so one inside a folder can't lead out of it. The file itself needn't exist yet.
    static func resolve(_ path: String) -> URL? {
        var path = path
        if path == "~" || path.hasPrefix("~/") {
            // The sandbox's own home isn't the one people mean.
            let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
            path = home + path.dropFirst()
        }
        guard path.hasPrefix("/") else { return nil }
        if let real = real(path) { return real }
        let url = URL(filePath: path).standardizedFileURL
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
        guard !isLink, let folder = real(url.deletingLastPathComponent().path) else { return nil }
        return folder.appending(path: url.lastPathComponent)
    }

    /// Whether two paths lead to one file, through a link or in other letter case too.
    static func isSame(_ first: URL, _ second: URL) -> Bool {
        var (one, other) = (stat(), stat())
        if stat(first.path, &one) == 0, stat(second.path, &other) == 0 {
            return one.st_dev == other.st_dev && one.st_ino == other.st_ino
        }
        return (resolve(first.path) ?? first).path == (resolve(second.path) ?? second).path
    }

    static func contains(_ url: URL, in folders: [URL]) -> Bool {
        folders.contains { folder in
            real(folder.path).map { url.pathComponents.starts(with: $0.pathComponents) } ?? false
        }
    }

    private static func real(_ path: String) -> URL? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return URL(filePath: String(cString: real))
    }
}
