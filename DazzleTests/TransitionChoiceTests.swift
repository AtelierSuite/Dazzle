@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@MainActor
@Suite("Choosing a transition")
struct TransitionChoiceTests {
    @Test("Every choice makes a transition that is found again, saved and read back")
    func roundTrips() throws {
        for choice in TransitionChoice.all {
            var presentation = Presentation.blank
            let state = EditorState()
            state.reconcile(with: presentation)
            let direction: SlideTransition.Direction = choice.availableDirections.contains(.up) ? .up : .right
            state.setTransition(choice.transition(direction: direction, duration: 1.5), in: &presentation)
            #expect(presentation.slides[0].shownTransition.flatMap(TransitionChoice.init) == choice)
            let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
            let read = try #require(saved.slides[0].shownTransition, "\(choice.id)")
            #expect(TransitionChoice(read) == choice, "\(choice.id)")
            #expect(read.duration == 1.5, "\(choice.id)")
            if choice.hasDirection { #expect(read.travelDirection == direction, "\(choice.id)") }
        }
    }

    @Test("Choices have names of their own in every language")
    func labels() throws {
        #if os(WASI)
        try loadWebTestStrings()
        #endif
        let labels = TransitionChoice.all.map(\.label)
        #expect(Set(labels).count == labels.count)
        for choice in TransitionChoice.all {
            #expect(!choice.label.hasPrefix("Transition.") && !choice.label.hasPrefix("Animation."), "\(choice.id)")
        }
    }

    @Test("None removes the transition, and Apply to All gives it to every slide")
    func removesAndApplies() throws {
        var presentation = Presentation.blank
        let state = EditorState()
        state.reconcile(with: presentation)
        state.addSlide(using: try #require(presentation.resources.orderedLayouts.first), in: &presentation)
        let push = try #require(TransitionChoice(named: "push")).transition(direction: .right)
        state.setTransition(push, toAll: true, in: &presentation)
        #expect(presentation.slides.allSatisfy { $0.transition == push })
        state.setTransition(nil, in: &presentation)
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        #expect(saved.slides.filter { $0.shownTransition != nil }.count == 1)
    }
}
