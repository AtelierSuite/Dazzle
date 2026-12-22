import Foundation

extension CompoundDocument {
    static func encryptedPackage(_ payload: Data, info: Data) throws -> Data {
        try archive(payload: payload, info: info, original: nil)
    }

    func replacingPackage(with payload: Data) throws -> Data {
        guard streams["Package"] != nil, !streamDirectory.isEmpty else { throw ZipError.notAnArchive }
        return try Self.archive(payload: payload, info: Data(), original: self)
    }

    private static func archive(payload: Data, info: Data, original: CompoundDocument?) throws -> Data {
        func words(_ values: [Int]) -> Data {
            var data = Data(capacity: 4 * values.count)
            for value in values {
                withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian) { data.append(contentsOf: $0) }
            }
            return data
        }
        func padded(_ data: Data, to block: Int) -> Data {
            data + Data(count: (block - data.count % block) % block)
        }
        func name(_ value: String) -> Data {
            let text = Data(value.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
            return words([text.count]) + padded(text, to: 4)
        }
        let version = words([1, 1, 1])
        let transform = "StrongEncryptionTransform"
        let space = "StrongEncryptionDataSpace"
        let package = "EncryptedPackage"
        let descriptor = name("Microsoft.Container.DataSpaces") + version
        let map = words([8, 1, 104, 1, 0]) + name(package) + name(space)
        let definition = words([8, 1]) + name(transform)
        let primary = words([88, 1]) + name("{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}")
            + name("Microsoft.Container.EncryptionTransform") + version + words([0, 0, 0, 4])

        var sectors = Data()
        var fat: [Int] = []
        var mini = Data()
        var miniFAT: [Int] = []
        func chain(_ count: Int, in table: inout [Int]) -> Int {
            let first = table.count
            for _ in 0..<count { table.append(table.count + 1) }
            table[table.count - 1] = -2
            return first
        }
        func store(_ data: Data, small: Bool = false) -> Int {
            guard !data.isEmpty else { return -2 }
            if small && data.count < 4096 {
                mini.append(padded(data, to: 64))
                return chain((data.count + 63) / 64, in: &miniFAT)
            }
            sectors.append(data)
            sectors.append(Data(count: (512 - data.count % 512) % 512))
            return chain((data.count + 511) / 512, in: &fat)
        }
        func entry(_ label: String, _ data: Data? = nil, left: Int = -1, right: Int = -1,
                   child: Int = -1, red: Bool = false, root: Bool = false) -> Data {
            let value = data ?? Data()
            let start = data.map { store($0, small: !root) } ?? 0
            var record = Data(name(label).dropFirst(4))
            record.append(Data(count: 64 - record.count))
            let type: UInt8 = root ? 5 : data == nil ? 1 : 2
            record.append(contentsOf: [UInt8((label.utf16.count + 1) * 2), 0, type, red ? 0 : 1])
            record.append(words([left, right, child]))
            record.append(Data(count: 36))
            record.append(words([start, value.count, 0]))
            return record
        }
        let firstDirectory: Int
        if let original {
            var records = original.streamDirectory
            guard records.count.isMultiple(of: 128), records.count >= 128 else { throw ZipError.notAnArchive }
            for i in stride(from: 128, to: records.count, by: 128) where records[i + 66] == 2 {
                let size = Int(records[i + 64])
                guard (2...64).contains(size), records[i + 65] == 0, size.isMultiple(of: 2),
                      let label = String(data: records[i..<(i + size - 2)], encoding: .utf16LittleEndian),
                      let bytes = original.streams[label] else { throw ZipError.notAnArchive }
                let value = label == "Package" ? payload : bytes
                records.replaceSubrange((i + 116)..<(i + 128), with: words([store(value, small: true), value.count, 0]))
            }
            records.replaceSubrange(116..<128, with: words([store(mini), mini.count, 0]))
            firstDirectory = store(records)
        } else {
            var directory = Data()
            directory += entry(package, payload)
            directory += entry("\u{6}DataSpaces", child: 4)
            directory += entry("Version", descriptor)
            directory += entry("DataSpaceMap", map, left: 3, right: 5)
            directory += entry("DataSpaceInfo", right: 7, child: 6)
            directory += entry(space, definition)
            directory += entry("TransformInfo", child: 8, red: true)
            directory += entry(transform, child: 9)
            directory += entry("\u{6}Primary", primary)
            directory += entry("EncryptionInfo", info, left: 2, right: 1)
            let root = entry("Root Entry", mini, child: 10, root: true)
            firstDirectory = store(root + directory)
        }
        let miniCount = (miniFAT.count + 127) / 128
        miniFAT += Array(repeating: -1, count: miniCount * 128 - miniFAT.count)
        let firstMini = store(words(miniFAT))

        var fatCount = 0, extra = 0
        while fatCount * 128 < fat.count + fatCount + extra {
            fatCount += 1
            extra = max(0, (fatCount - 109 + 126) / 127)
        }
        guard fat.count + fatCount + extra < 1_048_576 else { throw ZipError.notAnArchive }
        let firstExtra = fat.count
        let firstFAT = firstExtra + extra
        let indices = Array(firstFAT..<(firstFAT + fatCount))
        fat += Array(repeating: -4, count: extra)
        fat += Array(repeating: -3, count: fatCount)
        fat += Array(repeating: -1, count: fatCount * 128 - fat.count)
        var header = Data([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]) + Data(count: 16)
        header += Data([0x3e, 0, 3, 0, 0xfe, 0xff, 9, 0, 6, 0]) + Data(count: 6)
        header += words([0, fatCount, firstDirectory, 0, 4096, firstMini, miniCount, extra == 0 ? -2 : firstExtra, extra])
        header += words(Array(indices.prefix(109)) + Array(repeating: -1, count: max(0, 109 - fatCount)))
        for index in 0..<extra {
            let ids = indices.dropFirst(109 + 127 * index).prefix(127)
            sectors += words(Array(ids) + Array(repeating: -1, count: 127 - ids.count))
            sectors += words([index + 1 == extra ? -2 : firstExtra + index + 1])
        }
        sectors += words(fat)
        return header + sectors
    }
}
