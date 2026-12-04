import CoreGraphics
@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@Suite("Picking shapes inside groups")
@MainActor
struct GroupSelectionTests {
    /// A saved and reopened deck with a group of two rectangles, one at the
    /// left and one at the right, and a rectangle outside the group.
    private func deck() throws -> (Presentation, EditorState) {
        var presentation = Presentation.blank
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        for frame in [CGRect(x: 100, y: 100, width: 100, height: 100), CGRect(x: 300, y: 100, width: 100, height: 100),
                      CGRect(x: 600, y: 300, width: 50, height: 50)] {
            state.insertShape("rect", in: &presentation)
            if let id = state.selectedShapeID { state.setFrame(frame, of: id, in: &presentation) }
        }
        state.selectedShapeIDs = Array(presentation.slides[0].shapes.suffix(3).prefix(2).map(\.id))
        state.groupSelectedShapes(in: &presentation)
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        let reopened = EditorState()
        reopened.selectSlide(saved.slides[0].id)
        return (saved, reopened)
    }

    private func click(_ point: CGPoint, _ state: EditorState, _ presentation: Presentation, adding: Bool = false) {
        state.select(state.pick(in: presentation, entering: !adding) { slide in
            slide.shapes.reversed().first { !$0.isHidden && $0.frame.points.contains(point) }
        }, adding: adding)
    }

    private func group(in presentation: Presentation) throws -> SlideShape {
        try #require(presentation.slides[0].shapes.first { if case .group = $0.kind { true } else { false } })
    }

    private func members(of group: SlideShape) -> [SlideShape] {
        if case .group(let contents) = group.kind { contents.children } else { [] }
    }

    @Test("A click picks the group, the next the member under it, and the group stays open for its other members")
    func clickIntoGroup() throws {
        let (presentation, state) = try deck()
        let group = try group(in: presentation)
        let (left, right) = (members(of: group)[0], members(of: group)[1])

        click(CGPoint(x: 150, y: 150), state, presentation)
        #expect(state.selectedShapeIDs == [group.id])
        #expect(state.openGroupIDs.isEmpty)

        click(CGPoint(x: 150, y: 150), state, presentation)
        #expect(state.selectedShapeIDs == [left.id])
        #expect(state.openGroupIDs == [group.id])
        #expect(state.openGroup(in: presentation)?.id == group.id)
        #expect(state.selectedShape(in: presentation)?.frame.points == CGRect(x: 100, y: 100, width: 100, height: 100))

        click(CGPoint(x: 350, y: 150), state, presentation)
        #expect(state.selectedShapeIDs == [right.id])
        #expect(state.openGroupIDs == [group.id])

        click(CGPoint(x: 350, y: 150), state, presentation, adding: false)
        #expect(state.selectedShapeIDs == [right.id])

        click(CGPoint(x: 150, y: 150), state, presentation, adding: true)
        #expect(Set(state.selectedShapeIDs) == [left.id, right.id])
        #expect(state.openGroupIDs == [group.id])

        // Outside the group, the group closes.
        click(CGPoint(x: 620, y: 320), state, presentation)
        #expect(state.openGroupIDs.isEmpty)
        #expect(state.selectedShapeIDs.count == 1 && state.selectedShapeIDs[0] != group.id)

        click(CGPoint(x: 150, y: 150), state, presentation)
        click(CGPoint(x: 150, y: 150), state, presentation)
        click(CGPoint(x: 10, y: 10), state, presentation)
        #expect(state.openGroupIDs.isEmpty && state.selectedShapeIDs.isEmpty)
    }

    @Test("A member moved inside its group stays in the group, which grows to hold it, and the other member is kept as read")
    func moveMember() throws {
        var (presentation, state) = try deck()
        let group = try group(in: presentation)
        let (left, right) = (members(of: group)[0], members(of: group)[1])
        click(CGPoint(x: 150, y: 150), state, presentation)
        click(CGPoint(x: 150, y: 150), state, presentation)
        state.setTransform(frame: CGRect(x: 100, y: 250, width: 100, height: 100), rotation: 0, of: left.id, in: &presentation)

        let moved = try self.group(in: presentation)
        #expect(moved.id == group.id)
        #expect(members(of: moved).map(\.id) == [left.id, right.id])
        #expect(members(of: moved)[1] == right)
        #expect(moved.frame.points == CGRect(x: 100, y: 100, width: 300, height: 250))
        #expect(state.selectedShape(in: presentation)?.frame.points == CGRect(x: 100, y: 250, width: 100, height: 100))

        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        let reread = try self.group(in: saved)
        let placed = members(of: reread).map { SlideShape.ungrouped($0, from: reread, childFrame: childFrame(of: reread)).frame.points }
        #expect(placed == [CGRect(x: 100, y: 250, width: 100, height: 100), CGRect(x: 300, y: 100, width: 100, height: 100)])
    }

    @Test("Formatting a member changes only that member, and deleting one takes it out of the saved group")
    func formatAndDeleteMember() throws {
        var (presentation, state) = try deck()
        let group = try group(in: presentation)
        let (left, right) = (members(of: group)[0], members(of: group)[1])
        click(CGPoint(x: 350, y: 150), state, presentation)
        click(CGPoint(x: 350, y: 150), state, presentation)
        state.setFill(.solid(.rgb(0xFF0000)), in: &presentation)
        let filled = members(of: try self.group(in: presentation))
        #expect(filled[0] == left)
        #expect(filled[1].fill == .solid(.rgb(0xFF0000)))

        state.deleteSelectedShape(in: &presentation)
        #expect(members(of: try self.group(in: presentation)).map(\.id) == [left.id])
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        #expect(members(of: try self.group(in: saved)).map(\.shapeID) == [left.shapeID])
        #expect(!members(of: try self.group(in: saved)).contains { $0.shapeID == right.shapeID })
    }

    @Test("A member of a turned, flipped group goes back where it came from")
    func regroupTurned() {
        var group = SlideShape(shapeID: 2, name: "", kind: .shape, frame: EMURect(points: CGRect(x: 40, y: 60, width: 200, height: 100)))
        group.rotation = 30
        group.flipsHorizontally = true
        let childFrame = EMURect(points: CGRect(x: 0, y: 0, width: 400, height: 200))
        var member = SlideShape(shapeID: 3, name: "", kind: .shape, frame: EMURect(points: CGRect(x: 20, y: 40, width: 100, height: 60)))
        member.rotation = 10
        let back = SlideShape.regrouped(SlideShape.ungrouped(member, from: group, childFrame: childFrame), into: group, childFrame: childFrame)
        #expect(abs(back.frame.points.minX - 20) < 0.1 && abs(back.frame.points.minY - 40) < 0.1)
        #expect(abs(back.frame.points.width - 100) < 0.1 && abs(back.rotation - 10) < 0.001)
        #expect(!back.flipsHorizontally)
    }

    private func childFrame(of group: SlideShape) -> EMURect {
        if case .group(let contents) = group.kind { contents.childFrame } else { group.frame }
    }
}
