import DazzleEngine
import Foundation

@main
struct WatchDeck {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw CocoaError(.fileReadInvalidFileName) }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let deck = try PPTXReader.presentation(from: Data(contentsOf: url))
        let shots = [("01-remote", 2), ("02-chart", 3), ("03-start", 1)]
        guard deck.slides.count >= 3 else { throw CocoaError(.fileReadCorruptFile) }
        for (id, number) in shots {
            var state = RemoteState()
            state.canStart = true
            state.isPresenting = id != "03-start"
            state.title = url.deletingPathExtension().lastPathComponent
            state.slideNumber = number
            state.slideCount = deck.slides.count
            let slide = deck.slides[number - 1]
            guard let thumbnail = SlideExporter.image(of: slide, in: deck, width: 624, format: .jpeg) else {
                throw CocoaError(.fileWriteUnknown)
            }
            state.thumbnail = thumbnail
            let output = directory.appendingPathComponent(id + ".plist")
            let bytes = try PropertyListSerialization.data(fromPropertyList: state.context, format: .binary, options: 0)
            try bytes.write(to: output, options: .atomic)
        }
    }
}
