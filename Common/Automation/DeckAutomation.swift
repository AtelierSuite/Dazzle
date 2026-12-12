import DazzleEngine
import Foundation

enum DeckAutomation {
    enum Failure: Error, LocalizedError, Equatable {
        case noSuchSlide(Int, count: Int)
        case lastSlide
        case nothingFound(String)
        case emptyText

        var errorDescription: String? {
            switch self {
            case .noSuchSlide(let number, let count):
                String(format: String(localized: "Automation.Error.NoSuchSlide"), number, count)
            case .lastSlide:
                String(localized: "Automation.Error.LastSlide")
            case .nothingFound(let text):
                String(format: String(localized: "Automation.Error.NothingFound"), text)
            case .emptyText:
                String(localized: "Automation.Error.EmptyText")
            }
        }
    }

    // MARK: - Reading

    static func index(ofSlide number: Int, in presentation: Presentation) throws -> Int {
        guard number >= 1, number <= presentation.slides.count else {
            throw Failure.noSuchSlide(number, count: presentation.slides.count)
        }
        return number - 1
    }

    static func slideNumbers(_ range: String?, in presentation: Presentation) throws -> [Int] {
        let count = presentation.slides.count
        let text = (range ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Array(1...max(count, 1)).filter { $0 <= count } }
        var numbers: [Int] = []
        let normalized = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        for part in normalized.split(whereSeparator: { ",、;".contains($0) }) {
            let bounds = part.split(whereSeparator: { "-–~〜".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .compactMap(Int.init)
            guard let first = bounds.first else { continue }
            let last = bounds.count > 1 ? bounds[1] : first
            for number in min(first, last)...max(first, last) {
                guard number >= 1, number <= count else { throw Failure.noSuchSlide(number, count: count) }
                if !numbers.contains(number) { numbers.append(number) }
            }
        }
        return numbers
    }

    static func lines(of shape: SlideShape) -> [String] {
        guard !shape.isHidden else { return [] }
        var lines: [String] = []
        if let alt = shape.altText?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty, shape.text?.isEmpty ?? true {
            lines.append(String(format: String(localized: "Automation.Content.Described"), shape.accessibilityKind, alt))
        }
        switch shape.kind {
        case .group(let group):
            lines += group.children.flatMap(lines(of:))
        case .diagram(let members):
            lines += members.flatMap(lines(of:))
        case .table(let table):
            for row in table.rows {
                let cells = row.cells.filter { !$0.isMerged }
                    .map { $0.text?.plainText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? "" }
                if cells.contains(where: { !$0.isEmpty }) { lines.append(cells.joined(separator: " | ")) }
            }
        case .chart(let chart?):
            lines += chartLines(chart)
        case .picture(let picture) where shape.altText?.trimmingCharacters(in: .whitespaces).isEmpty ?? true:
            lines.append(String(format: String(localized: "Automation.Content.Undescribed"), picture.standInLabel))
        default:
            break
        }
        if let text = shape.text {
            for paragraph in text.paragraphs {
                let line = paragraph.plainText.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                let indent = String(repeating: "  ", count: max(paragraph.properties.level ?? 0, 0))
                lines.append(indent + line)
            }
        }
        return lines
    }

    private static func chartLines(_ chart: Chart) -> [String] {
        var lines = [String(format: String(localized: "Automation.Content.Chart"), chart.title ?? "")
            .trimmingCharacters(in: .whitespaces)]
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 4
        for series in chart.plots.flatMap(\.series) {
            let values = series.values.enumerated().map { index, value -> String in
                let label = chart.categories.indices.contains(index) ? chart.categories[index] : "\(index + 1)"
                return label + ": " + (value.flatMap { formatter.string(from: NSNumber(value: $0)) } ?? "–")
            }
            lines.append("  " + (series.name.isEmpty ? "" : series.name + " — ") + values.joined(separator: ", "))
        }
        return lines
    }

    static func describe(slide number: Int, in presentation: Presentation) -> String {
        let slide = presentation.slides[number - 1]
        var heading = String(format: String(localized: "Automation.Content.SlideHeading"), number, presentation.slides.count)
        if let title = slide.title { heading += " — " + title }
        if slide.isHidden { heading += " " + String(localized: "Automation.Content.Hidden") }
        var lines = [heading]
        let titleText = slide.title
        for shape in slide.shapes {
            var shapeLines = Self.lines(of: shape)
            if shape.placeholder?.isTitle == true, shapeLines.joined(separator: " ") == titleText { shapeLines = [] }
            lines += shapeLines
        }
        let notes = slide.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            lines.append(String(localized: "Automation.Content.Notes"))
            lines += notes.components(separatedBy: "\n").map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    static func contents(of presentation: Presentation, slides numbers: [Int]) -> String {
        numbers.map { describe(slide: $0, in: presentation) }.joined(separator: "\n\n")
    }

    static func outline(of presentation: Presentation) -> [String] {
        presentation.slides.map { slide in
            slide.title ?? slide.shapes.lazy.flatMap(lines(of:)).first?.trimmingCharacters(in: .whitespaces) ?? ""
        }
    }

    static func searchableText(of presentation: Presentation, limit: Int = 4000) -> String {
        var text = ""
        for slide in presentation.slides {
            for line in slide.shapes.flatMap(lines(of:)) + [slide.notes] where !line.isEmpty {
                text += line.trimmingCharacters(in: .whitespaces) + "\n"
                if text.count >= limit { return String(text.prefix(limit)) }
            }
        }
        return text
    }

    static func find(_ text: String, in presentation: Presentation, matchesCase: Bool = false) -> [String] {
        presentation.matches(for: FindQuery(text: text, matchesCase: matchesCase)).map { match in
            let number = (presentation.index(of: match.slideID) ?? 0) + 1
            let place = match.place == .notes ? " " + String(localized: "Automation.Content.InNotes") : ""
            return String(format: String(localized: "Automation.Content.Match"), number) + place + ": "
                + match.excerpt.replacingOccurrences(of: "\n", with: " ")
        }
    }
}
