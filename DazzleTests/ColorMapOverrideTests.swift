@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@MainActor
@Suite("Slide colour mapping")
struct ColorMapOverrideTests {
    private static let swapped = """
        <p:clrMapOvr><a:overrideClrMapping bg1="dk1" tx1="lt1" bg2="dk2" tx2="lt2" accent1="accent1" accent2="accent2" \
        accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/></p:clrMapOvr>
        """

    private func deck(_ change: (inout [String: Data], String) throws -> Void) throws -> Data {
        var entries = try ZipArchive.entries(in: PPTXWriter.data(from: .blank))
        let slide = try #require(entries.keys.filter { $0.hasPrefix("ppt/slides/slide") }.sorted().first)
        try change(&entries, slide)
        return try ZipArchive.archive(entries: entries.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
    }

    private func swappingMapping(in entries: inout [String: Data], slide: String) throws {
        let xml = String(decoding: try #require(entries[slide]), as: UTF8.self)
        let range = try #require(xml.range(of: "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"))
        entries[slide] = Data(xml.replacingCharacters(in: range, with: Self.swapped).utf8)
    }

    @Test("A slide that swaps bg1 and tx1 is drawn with them swapped")
    func slideOverride() throws {
        let plain = try PPTXReader.presentation(from: deck { _, _ in })
        let plainStyle = SlideStyleContext(presentation: plain, slide: plain.slides[0])
        let read = try PPTXReader.presentation(from: deck(swappingMapping))
        let style = SlideStyleContext(presentation: read, slide: read.slides[0])
        #expect(style.color(.scheme("bg1")) == plainStyle.color(.scheme("tx1")))
        #expect(style.color(.scheme("tx1")) == plainStyle.color(.scheme("bg1")))
        #expect(style.color(.scheme("accent1")) == plainStyle.color(.scheme("accent1")))
    }

    @Test("The mapping stays with the slide when it is edited, duplicated and saved")
    func survivesSaving() throws {
        var presentation = try PPTXReader.presentation(from: deck(swappingMapping))
        let state = EditorState()
        state.reconcile(with: presentation)
        state.duplicateSlide(presentation.slides[0].id, in: &presentation)
        presentation.slides[0].notes = "Edited"
        presentation.slides[0].areNotesModified = true
        presentation.slides[0].isModified = true
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        #expect(saved.slides.count == 2)
        for slide in saved.slides {
            #expect(slide.colorMapOverride?["bg1"] == "dk1")
            #expect(slide.colorMapOverride?["tx1"] == "lt1")
        }
    }

    @Test("A theme override part replaces the colours it gives and keeps the rest")
    func themeOverride() throws {
        let data = try deck { entries, slide in
            let name = (slide as NSString).lastPathComponent
            let relationshipsPath = "ppt/slides/_rels/\(name).rels"
            let relationships = String(decoding: try #require(entries[relationshipsPath]), as: UTF8.self)
            entries[relationshipsPath] = Data(relationships.replacingOccurrences(
                of: "</Relationships>",
                with: "<Relationship Id=\"rIdOverride\" Type=\"\(OOXML.RelationshipType.themeOverride)\" "
                    + "Target=\"../theme/themeOverride1.xml\"/></Relationships>"
            ).utf8)
            entries["ppt/theme/themeOverride1.xml"] = Data("""
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <a:themeOverride xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:clrScheme name="Dark">\
                <a:dk1><a:srgbClr val="101010"/></a:dk1><a:lt1><a:srgbClr val="FAFAFA"/></a:lt1>\
                <a:dk2><a:srgbClr val="202020"/></a:dk2><a:lt2><a:srgbClr val="EEEEEE"/></a:lt2>\
                <a:accent1><a:srgbClr val="AA0000"/></a:accent1><a:accent2><a:srgbClr val="00AA00"/></a:accent2>\
                <a:accent3><a:srgbClr val="0000AA"/></a:accent3><a:accent4><a:srgbClr val="AAAA00"/></a:accent4>\
                <a:accent5><a:srgbClr val="AA00AA"/></a:accent5><a:accent6><a:srgbClr val="00AAAA"/></a:accent6>\
                <a:hlink><a:srgbClr val="0000FF"/></a:hlink><a:folHlink><a:srgbClr val="800080"/></a:folHlink>\
                </a:clrScheme></a:themeOverride>
                """.utf8)
        }
        let plain = try PPTXReader.presentation(from: deck { _, _ in })
        let read = try PPTXReader.presentation(from: data)
        let style = SlideStyleContext(presentation: read, slide: read.slides[0])
        #expect(style.color(.scheme("accent1")).hexValue == 0xAA0000)
        #expect(style.color(.scheme("tx1")).hexValue == 0x101010)
        let plainTheme = SlideStyleContext(presentation: plain, slide: plain.slides[0]).theme
        #expect(style.theme.majorFont == plainTheme.majorFont)
        #expect(style.theme.fillStyles == plainTheme.fillStyles)
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: read))
        #expect(SlideStyleContext(presentation: saved, slide: saved.slides[0]).color(.scheme("accent1")).hexValue == 0xAA0000)
    }
}
