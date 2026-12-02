#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

extension SlideShape {
    /// A shape standing on the slide put back into `group`'s member space:
    /// the reverse of `ungrouped(_:from:childFrame:)`.
    public static func regrouped(_ shape: SlideShape, into group: SlideShape, childFrame: EMURect) -> SlideShape {
        var member = shape
        let groupFrame = group.frame.points
        let center = CGPoint(x: groupFrame.midX, y: groupFrame.midY)
        let frame = shape.frame.points
        var middle = CGPoint(x: frame.midX, y: frame.midY)
        var rotation = shape.rotation - group.rotation
        if group.rotation != 0 {
            let radians = -group.rotation * .pi / 180
            let dx = middle.x - center.x
            let dy = middle.y - center.y
            middle = CGPoint(x: center.x + dx * cos(radians) - dy * sin(radians), y: center.y + dx * sin(radians) + dy * cos(radians))
        }
        if group.flipsVertically {
            middle.y = 2 * center.y - middle.y
            member.flipsVertically.toggle()
            rotation = -rotation
        }
        if group.flipsHorizontally {
            middle.x = 2 * center.x - middle.x
            member.flipsHorizontally.toggle()
            rotation = -rotation
        }
        member.frame = EMURect(points: CGRect(
            x: middle.x - frame.width / 2, y: middle.y - frame.height / 2, width: frame.width, height: frame.height
        ))
        member.rotation = normalized(rotation)
        return member.placed(from: group.frame, into: childFrame)
    }

    /// Fits a square-on group's frame to its members, as PowerPoint does
    /// once one of them has moved, keeping where they stand on the slide.
    mutating func fitGroupToMembers() {
        guard case .group(var contents) = kind, rotation == 0, !flipsHorizontally, !flipsVertically,
              contents.childFrame.width > 0, contents.childFrame.height > 0, !contents.children.isEmpty else { return }
        let bounds = contents.children.map(\.boundingBox).reduce(CGRect.null) { $0.union($1) }
        let childFrame = EMURect(points: bounds)
        guard childFrame != contents.childFrame else { return }
        let placed = SlideShape(shapeID: 0, name: "", kind: .shape, frame: childFrame)
            .placed(from: contents.childFrame, into: frame)
        frame = placed.frame
        contents.childFrame = childFrame
        kind = .group(contents)
        edits.insert(.transform)
    }
}

extension Slide {
    /// The slide with the group `id` opened: its members standing on the
    /// slide in its place, where it shows them, to be picked and edited as
    /// any shape is. Nil when there is no such group on the slide.
    public func opening(_ id: SlideShape.ID) -> Slide? {
        guard let index = shapes.firstIndex(where: { $0.id == id }), case .group(let contents) = shapes[index].kind else {
            return nil
        }
        var opened = self
        opened.shapes.replaceSubrange(index...index, with: contents.children.map {
            SlideShape.ungrouped($0, from: shapes[index], childFrame: contents.childFrame)
        })
        return opened
    }

    /// The members of the group `id`, as `opened` left them, gathered back
    /// into it. Shapes made while it was open among its members join it;
    /// the group goes once it has none left.
    public func closing(_ id: SlideShape.ID, from opened: Slide) -> Slide {
        guard let index = shapes.firstIndex(where: { $0.id == id }), case .group(var contents) = shapes[index].kind else {
            return opened
        }
        let group = shapes[index]
        let originals = Dictionary(contents.children.map { ($0.id, $0) }) { first, _ in first }
        let memberIDs = Set(contents.children.flatMap(\.flattened).map(\.id))
        let known = Set(shapes.flatMap(\.flattened).map(\.id))
        let gathered = opened.shapes.indices.filter { opened.shapes[$0].flattened.contains { memberIDs.contains($0.id) } }
        var result = opened
        guard let first = gathered.first, let last = gathered.last else { return result }
        let members = opened.shapes.indices.filter { index in
            gathered.contains(index) || (first...last ~= index && !known.contains(opened.shapes[index].id))
        }

        let children = members.map { index -> SlideShape in
            let shape = opened.shapes[index]
            guard let original = originals[shape.id] else {
                return SlideShape.regrouped(shape, into: group, childFrame: contents.childFrame)
            }
            let standing = SlideShape.ungrouped(original, from: group, childFrame: contents.childFrame)
            if shape == standing { return original }
            var member = shape
            member.edits = original.edits.union(shape.edits.subtracting(standing.edits))
            let isMoved = shape.frame != standing.frame || shape.rotation != standing.rotation
                || shape.flipsHorizontally != standing.flipsHorizontally || shape.flipsVertically != standing.flipsVertically
            if isMoved {
                member = SlideShape.regrouped(member, into: group, childFrame: contents.childFrame)
                member.hasOwnFrame = true
                member.edits.insert(.transform)
            } else {
                member.frame = original.frame
                member.rotation = original.rotation
                member.flipsHorizontally = original.flipsHorizontally
                member.flipsVertically = original.flipsVertically
                member.textFrame = original.textFrame
                member.hasOwnFrame = original.hasOwnFrame
            }
            return member
        }

        var closed = group
        if children != contents.children {
            if children.map(\.id) != contents.children.map(\.id) { closed.edits.insert(.members) }
            contents.children = children
            closed.kind = .group(contents)
            closed.fitGroupToMembers()
        }
        let memberSet = Set(members)
        var others = opened.shapes.indices.filter { !memberSet.contains($0) }.map { opened.shapes[$0] }
        others.insert(closed, at: first)
        result.shapes = others
        return result
    }
}
