import Foundation

struct MCPHTTPRequest: Equatable, Sendable {
    struct Header: Equatable, Sendable {
        var name: String
        var value: String
    }

    var method: String
    var path: String
    var headers: [Header] = []
    var body = Data()

    fileprivate func values(_ name: String) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }
}

/// Puts one request together from the pieces it arrives in, going over each only once.
struct MCPHTTPReader {
    struct Refusal: Error, Equatable {
        var status: Int
    }

    static let headerLimit = 64 * 1024
    static let bodyLimit = 64 * 1024 * 1024

    private enum Part {
        case head
        case body(length: Int)
        case chunkSize
        case chunk(remaining: Int)
        case chunkEnd
        case trailer(length: Int)
    }

    private static let newline = Data("\r\n".utf8)

    private var buffer = Data()
    private var part = Part.head
    private var request = MCPHTTPRequest(method: "", path: "")

    /// Takes in more of the request, and gives it once all of it has arrived.
    mutating func append(_ data: Data) throws -> MCPHTTPRequest? {
        // Only what the last piece can have completed is looked through again.
        let searched = max(buffer.count - 3, 0)
        buffer.append(data)
        var index = buffer.startIndex
        while true {
            switch part {
            case .head:
                guard let end = buffer.range(of: Data("\r\n\r\n".utf8), in: (buffer.startIndex + searched)..<buffer.endIndex) else {
                    guard buffer.count <= Self.headerLimit else { throw Refusal(status: 431) }
                    return nil
                }
                guard end.lowerBound - buffer.startIndex <= Self.headerLimit else { throw Refusal(status: 431) }
                try readHead(buffer[..<end.lowerBound])
                index = end.upperBound
            case .body(let length):
                let count = min(length - request.body.count, buffer.endIndex - index)
                request.body.append(buffer[index..<(index + count)])
                index += count
                return request.body.count == length ? request : wait(from: index)
            case .chunkSize:
                guard let line = try line(from: &index) else { return wait(from: index) }
                let digits = line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
                guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Refusal(status: 400) }
                guard let size = Int(digits, radix: 16), size <= Self.bodyLimit - request.body.count else { throw Refusal(status: 413) }
                part = size == 0 ? .trailer(length: 0) : .chunk(remaining: size)
            case .chunk(let remaining):
                let count = min(remaining, buffer.endIndex - index)
                request.body.append(buffer[index..<(index + count)])
                index += count
                part = count == remaining ? .chunkEnd : .chunk(remaining: remaining - count)
                if count < remaining { return wait(from: index) }
            case .chunkEnd:
                guard buffer.endIndex - index >= Self.newline.count else { return wait(from: index) }
                guard buffer[index..<(index + Self.newline.count)] == Self.newline else { throw Refusal(status: 400) }
                index += Self.newline.count
                part = .chunkSize
            case .trailer(let length):
                guard let line = try line(from: &index) else { return wait(from: index) }
                if line.isEmpty { return request }
                guard length + line.utf8.count <= Self.headerLimit else { throw Refusal(status: 431) }
                part = .trailer(length: length + line.utf8.count)
            }
        }
    }

    private mutating func wait(from index: Data.Index) -> MCPHTTPRequest? {
        if index != buffer.startIndex { buffer = Data(buffer[index...]) }
        return nil
    }

    private func line(from index: inout Data.Index) throws -> String? {
        guard let end = buffer.range(of: Self.newline, in: index..<buffer.endIndex) else {
            // The first half of the line ending may be there already.
            guard buffer.endIndex - index <= Self.headerLimit + 1 else { throw Refusal(status: 431) }
            return nil
        }
        guard end.lowerBound - index <= Self.headerLimit else { throw Refusal(status: 431) }
        guard let line = String(data: buffer[index..<end.lowerBound], encoding: .utf8) else { throw Refusal(status: 400) }
        index = end.upperBound
        return line
    }

    private mutating func readHead(_ data: Data) throws {
        guard let head = String(data: data, encoding: .utf8) else { throw Refusal(status: 400) }
        let lines = head.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard start.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(start[2]) else { throw Refusal(status: 400) }
        request = MCPHTTPRequest(method: String(start[0]), path: String(start[1].prefix { $0 != "?" }), headers: try lines.dropFirst().map { line in
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex, !line[..<colon].contains(where: \.isWhitespace) else {
                throw Refusal(status: 400)
            }
            return .init(name: String(line[..<colon]), value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        })
        let hosts = request.values("Host").count
        guard hosts == 1 || hosts == 0 && start[2] == "HTTP/1.0" else { throw Refusal(status: 400) }
        let (lengths, encodings) = (request.values("Content-Length"), request.values("Transfer-Encoding"))
        guard lengths.count <= 1, lengths.isEmpty || encodings.isEmpty else { throw Refusal(status: 400) }
        if !encodings.isEmpty {
            guard encodings.count == 1, encodings[0].lowercased() == "chunked" else { throw Refusal(status: 501) }
            part = .chunkSize
        } else {
            let text = lengths.first ?? "0"
            guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw Refusal(status: 400) }
            guard let length = Int(text), length <= Self.bodyLimit else { throw Refusal(status: 413) }
            part = .body(length: length)
        }
    }
}
