import DazzleEngine
import SwiftUI

struct MotionEditor: View {
    let presentation: Presentation
    let slide: Slide
    let animation: ShapeAnimation
    let path: MotionPath
    let commit: (MotionPath) -> Void
    @State private var draft: [CGPoint]?

    var body: some View {
        let size = presentation.slideSize.points
        let frame = slide.shapes.flatMap(\.flattened).first { $0.shapeID == animation.shapeID }?.frame.points ?? .zero
        let points = draft ?? path.onSlide(frame: frame, size: size)
        GeometryReader { proxy in
            let w = max(proxy.size.width, 1), h = max(proxy.size.height, 1)
            let locations = points.map { CGPoint(x: $0.x * w, y: $0.y * h) }
            Canvas { context, bounds in
                context.withCGContext { SlideRenderer(presentation: presentation, slide: slide).draw(in: $0, size: bounds) }
                var line = Path()
                line.addLines(locations)
                context.stroke(line, with: .color(.blue), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            }
            .onTapGesture { location in
                save(points + [CGPoint(x: location.x / w, y: location.y / h)])
            }
            ForEach(locations.indices, id: \.self) { i in
                Circle().fill(i == 0 ? Color.green : .blue).stroke(.white, lineWidth: 2)
                    .frame(width: 14, height: 14).padding(7).contentShape(Rectangle())
                    .position(x: min(max(0, locations[i].x), w), y: min(max(0, locations[i].y), h))
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("motion")).onChanged { gesture in
                        var moved = points
                        moved[i] = CGPoint(x: gesture.location.x / w, y: gesture.location.y / h)
                        draft = moved
                    }.onEnded { _ in
                        if let draft { save(draft) }
                        draft = nil
                    })
                    .onTapGesture(count: 2) {
                        if points.count > 2 { var reduced = points; reduced.remove(at: i); save(reduced) }
                    }
            }
        }
        .coordinateSpace(name: "motion")
        .aspectRatio(size, contentMode: .fit)
        .padding(8)
    }

    private func save(_ points: [CGPoint]) {
        var edited = path
        edited.usesSlideOrigin = true
        edited.setPoints(points)
        commit(edited)
    }
}
