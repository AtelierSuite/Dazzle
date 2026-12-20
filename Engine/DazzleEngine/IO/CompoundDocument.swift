import Foundation

public struct CompoundDocument {
    public static func matches(_ data: Data) -> Bool {
        data.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])
    }

    public let streams: [String: Data]

    public init(_ data: Data) throws {
        let invalid = ZipError.notAnArchive
        guard Self.matches(data), data.count >= 512, data.count <= 512 * 1024 * 1024 else { throw invalid }
        let bytes = [UInt8](data)
        func read(_ b: [UInt8], _ i: Int) -> Int {
            let lo = UInt32(b[i]) | UInt32(b[i + 1]) << 8
            let hi = UInt32(b[i + 2]) | UInt32(b[i + 3]) << 8
            return Int(Int32(bitPattern: lo | (hi << 16)))
        }
        guard [9, 12].contains(bytes[30]), bytes[31] == 0, bytes[32] == 6, bytes[33] == 0,
              bytes[28] == 254, bytes[29] == 255, read(bytes, 56) == 4096 else { throw invalid }
        let size = 1 << Int(bytes[30])
        let count = bytes.count / size - 1
        let fatCount = read(bytes, 44)
        guard fatCount > 0, fatCount <= count, fatCount <= 16384 else { throw invalid }
        func offset(_ id: Int) throws -> Int {
            guard id >= 0 && id < count else { throw invalid }
            return (id + 1) * size
        }
        var sectors = stride(from: 76, to: 512, by: 4).map { read(bytes, $0) }.filter { $0 >= 0 }
        var next = read(bytes, 68)
        var visited = Set<Int>()
        while sectors.count < fatCount {
            guard visited.insert(next).inserted, visited.count <= 132 else { throw invalid }
            let start = try offset(next)
            for i in stride(from: start, to: start + size - 4, by: 4) where read(bytes, i) >= 0 { sectors.append(read(bytes, i)) }
            next = read(bytes, start + size - 4)
        }
        guard sectors.count == fatCount, Set(sectors).count == fatCount else { throw invalid }
        let fat = try sectors.map(offset)
        func chain(_ start: Int, limit: Int) throws -> [UInt8] {
            var id = start
            var result: [UInt8] = []
            var seen = Set<Int>()
            while id != -2 {
                let pos = try offset(id)
                guard seen.insert(id).inserted, result.count < limit, id / (size / 4) < fat.count else { throw invalid }
                result += bytes[pos..<pos + min(size, limit - result.count)]
                id = read(bytes, fat[id / (size / 4)] + (id % (size / 4)) * 4)
            }
            return result
        }
        let directory = try chain(read(bytes, 48), limit: 8 * 1024 * 1024)
        guard directory.count >= 128, directory[66] == 5 else { throw invalid }
        let miniCount = read(bytes, 64)
        guard miniCount >= 0, miniCount <= count else { throw invalid }
        let miniFAT = miniCount > 0 ? try chain(read(bytes, 60), limit: miniCount * size) : []
        let mini = miniCount > 0 ? try chain(read(directory, 116), limit: 16 * 1024 * 1024) : []
        var result: [String: Data] = [:]
        for i in stride(from: 128, through: directory.count - 128, by: 128) where directory[i + 66] == 2 {
            let length = Int(directory[i + 64])
            guard (2...64).contains(length), length % 2 == 0 else { throw invalid }
            let name = String(decoding: stride(from: i, to: i + length - 2, by: 2).map {
                UInt16(directory[$0]) | UInt16(directory[$0 + 1]) << 8
            }, as: UTF16.self)
            guard ["EncryptionInfo", "EncryptedPackage", "PowerPoint Document"].contains(name) else { continue }
            guard result[name] == nil else { throw invalid }
            if name == "PowerPoint Document" { result[name] = Data(); continue }
            let lengthInBytes = read(directory, i + 120)
            guard lengthInBytes > 0, lengthInBytes <= bytes.count, name != "EncryptionInfo" || lengthInBytes <= 1_048_576 else { throw invalid }
            var id = read(directory, i + 116)
            var stream = Data()
            if lengthInBytes < 4096 {
                var seen = Set<Int>()
                while id != -2 {
                    guard id >= 0, id < mini.count / 64, id < miniFAT.count / 4,
                          seen.insert(id).inserted, stream.count < lengthInBytes else { throw invalid }
                    stream.append(contentsOf: mini[id * 64..<id * 64 + min(64, lengthInBytes - stream.count)])
                    id = read(miniFAT, id * 4)
                }
            } else { stream = Data(try chain(id, limit: lengthInBytes)) }
            guard stream.count == lengthInBytes else { throw invalid }
            result[name] = stream
        }
        streams = result
    }
}
