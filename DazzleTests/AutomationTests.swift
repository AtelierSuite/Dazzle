@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@Suite("Automation")
struct AutomationTests {
    private func outlinedDeck() throws -> Presentation {
        try DeckAutomation.presentation(title: "Quarterly Review", subtitle: "Finance team", slides: [
            (title: "Revenue", points: ["Up 12% on last year", "Japan grew fastest"], notes: "Start with the headline."),
            (title: "Costs", points: ["Travel down 8%"], notes: ""),
        ])
    }

    @Test("Slide ranges read numbers, spans and lists, in full-width digits too")
    func slideRanges() throws {
        var deck = Presentation.blank
        for _ in 0..<9 { try DeckAutomation.addSlide(title: "Slide", points: [], notes: nil, in: &deck) }
        #expect(try DeckAutomation.slideNumbers(nil, in: deck) == Array(1...10))
        #expect(try DeckAutomation.slideNumbers("3", in: deck) == [3])
        #expect(try DeckAutomation.slideNumbers("2-4, 7", in: deck) == [2, 3, 4, 7])
        #expect(try DeckAutomation.slideNumbers("５〜６", in: deck) == [5, 6])
        #expect(throws: DeckAutomation.Failure.noSuchSlide(11, count: 10)) {
            try DeckAutomation.slideNumbers("11", in: deck)
        }
    }

    @Test("An outline becomes a title slide and a titled slide with points and notes for each entry")
    func outline() throws {
        let deck = try outlinedDeck()
        #expect(deck.slides.count == 3)
        #expect(deck.slides[0].title == "Quarterly Review")
        #expect(deck.slides[1].title == "Revenue")
        #expect(deck.slides[1].notes == "Start with the headline.")
        let body = deck.slides[1].shapes.first { $0.placeholder.map { !$0.isTitle } ?? false }
        #expect(body?.text?.plainText == "Up 12% on last year\nJapan grew fastest")
        #expect(DeckAutomation.outline(of: deck) == ["Quarterly Review", "Revenue", "Costs"])
    }

    @Test("A new presentation survives being saved and read back")
    func roundTrip() throws {
        let deck = try PPTXReader.presentation(from: PPTXWriter.data(from: outlinedDeck()))
        #expect(deck.slides.map(\.title) == ["Quarterly Review", "Revenue", "Costs"])
        #expect(deck.slides[1].notes == "Start with the headline.")
        let text = DeckAutomation.contents(of: deck, slides: [2])
        #expect(text.contains("Japan grew fastest"))
        #expect(text.contains("Start with the headline."))
    }

    @Test("Slides are added where asked, and the last slide can't be deleted")
    func addAndDelete() throws {
        var deck = try outlinedDeck()
        let number = try DeckAutomation.addSlide(title: "Agenda", points: ["Revenue", "Costs"], notes: nil, after: 1, in: &deck)
        #expect(number == 2)
        #expect(deck.slides[1].title == "Agenda")
        try DeckAutomation.deleteSlide(2, in: &deck)
        #expect(deck.slides.map(\.title) == ["Quarterly Review", "Revenue", "Costs"])
        var single = Presentation.blank
        #expect(throws: DeckAutomation.Failure.lastSlide) { try DeckAutomation.deleteSlide(1, in: &single) }
    }

    @Test("Text is found and replaced on slides and in notes")
    func findAndReplace() throws {
        var deck = try outlinedDeck()
        #expect(DeckAutomation.find("headline", in: deck).count == 1)
        #expect(try DeckAutomation.replace("Japan", with: "Korea", in: &deck) == 1)
        #expect(DeckAutomation.searchableText(of: deck).contains("Korea grew fastest"))
        #expect(throws: DeckAutomation.Failure.nothingFound("Mars")) {
            try DeckAutomation.replace("Mars", with: "Venus", in: &deck)
        }
    }

    @Test("Speaker notes are replaced")
    func notes() throws {
        var deck = try outlinedDeck()
        try DeckAutomation.setNotes("Thank everyone.", ofSlide: 3, in: &deck)
        #expect(deck.slides[2].notes == "Thank everyone.")
        #expect(deck.slides[2].areNotesModified)
    }
}
