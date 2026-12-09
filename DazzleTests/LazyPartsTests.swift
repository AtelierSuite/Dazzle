@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@MainActor
@Suite("Parts read when asked for")
struct LazyPartsTests {
    private static let moviePath = "ppt/media/movie1.mp4"
    private static let soundPath = "ppt/media/sound1.wav"

    private func noise(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            for index in stride(from: 0, to: count - 7, by: 8) {
                raw.storeBytes(of: generator.next() as UInt64, toByteOffset: index, as: UInt64.self)
            }
        }
        return data
    }

    private func deck(movie: Data, sound: Data) throws -> Data {
        var entries = try ZipArchive.entries(in: PPTXWriter.data(from: .blank))
        entries[Self.moviePath] = movie
        entries[Self.soundPath] = sound
        return try ZipArchive.archive(entries: entries.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
    }

    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    @Test("Media stays as the file stores it, and reads back whole")
    func mediaIsDeferred() throws {
        let movie = noise(200_000)
        let sound = Data(repeating: 7, count: 300_000)
        let archive = try deck(movie: movie, sound: sound)
        let presentation = try PPTXReader.presentation(from: archive)
        guard case .stored(let storedMovie) = presentation.package.parts.content(at: Self.moviePath),
              case .stored(let storedSound) = presentation.package.parts.content(at: Self.soundPath) else {
            Issue.record("Media was read on opening")
            return
        }
        #expect(storedMovie.method == 0)
        #expect(storedSound.method == 8)
        #expect(storedSound.payload.count < 10_000)
        // The stored movie is the archive's own bytes, not a copy of them.
        archive.withUnsafeBytes { whole in
            storedMovie.payload.withUnsafeBytes { part in
                let start = UInt(bitPattern: whole.baseAddress), address = UInt(bitPattern: part.baseAddress)
                #expect(address >= start && address + UInt(part.count) <= start + UInt(whole.count))
            }
        }
        #expect(presentation.data(at: Self.moviePath) == movie)
        #expect(presentation.data(at: Self.soundPath) == sound)
        #expect(presentation.partNames.contains(Self.moviePath))
        if case .stored = presentation.package.parts.content(at: "ppt/presentation.xml") {
            Issue.record("The presentation part was not read")
        }
    }

    @Test("Saving copies media as it is stored, edited or not")
    func savingCopiesMedia() throws {
        let movie = noise(200_000)
        let sound = Data(repeating: 7, count: 300_000)
        let archive = try deck(movie: movie, sound: sound)
        let before = try ZipArchive.compressedEntries(in: archive)
        var presentation = try PPTXReader.presentation(from: archive)
        let state = EditorState()
        state.reconcile(with: presentation)
        state.addSlide(using: try #require(presentation.resources.orderedLayouts.first), in: &presentation)
        let saved = try PPTXWriter.data(from: presentation)
        let after = try ZipArchive.compressedEntries(in: saved)
        #expect(after[Self.moviePath] == before[Self.moviePath])
        #expect(after[Self.soundPath] == before[Self.soundPath])
        let reopened = try PPTXReader.presentation(from: saved)
        #expect(reopened.slides.count == 2)
        #expect(reopened.data(at: Self.moviePath) == movie)
        #expect(reopened.data(at: Self.soundPath) == sound)
    }

    @Test("A damaged picture doesn't stop the presentation opening")
    func damagedMedia() throws {
        let sound = Data(repeating: 7, count: 300_000)
        var archive = try deck(movie: noise(1_000), sound: sound)
        let stored = try #require(try ZipArchive.compressedEntries(in: archive)[Self.soundPath])
        let range = try #require(archive.range(of: stored.payload))
        archive[range.lowerBound + stored.payload.count / 2] ^= 0xFF
        let presentation = try PPTXReader.presentation(from: archive)
        #expect(presentation.slides.count == 1)
        #expect(presentation.data(at: Self.soundPath) != sound)
    }

    @Test("Opening a presentation with a large movie doesn't bring the movie into memory")
    func largeMovie() throws {
        let size = 96 * 1024 * 1024
        let url = FileManager.default.temporaryDirectory.appending(path: "LazyParts-\(UUID().uuidString).pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try deck(movie: noise(size), sound: Data(repeating: 7, count: 1_000)).write(to: url)

        let before = footprint()
        let archive = try Data(contentsOf: url, options: .alwaysMapped)
        let presentation = try PPTXReader.presentation(from: archive)
        let grown = footprint() - before
        #expect(presentation.slides.count == 1)
        #expect(grown < size / 4, "Opening took \(grown / 1_048_576) MB for a \(size / 1_048_576) MB movie")
        #expect(presentation.data(at: Self.moviePath)?.count == size)
    }
}
