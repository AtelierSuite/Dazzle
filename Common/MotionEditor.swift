import DazzleEngine
import SwiftUI

struct MotionEditor: View {
    let presentation: Presentation
    let slide: Slide
    let animation: ShapeAnimation
    let path: MotionPath
    let commit: (MotionPath) -> Void
    @State private var draft: [MotionPath.Node]?

    var body: some View {
        let size = presentation.slideSize.points
        let frame = slide.shapes.flatMap(\.flattened).first { $0.shapeID == animation.shapeID }?.frame.points ?? .zero
        let points = draft ?? path.nodes(frame: frame, size: size)
        Toggle("Animation.CurvedPath", isOn: Binding(
            get: { points.contains(where: \.isControl) }, set: { save(points, curved: $0) }
        ))
        Toggle("Animation.AlignToPath", isOn: Binding(
            get: { path.alignsToPath }, set: { value in
                var edited = path
                edited.alignsToPath = value
                commit(edited)
            }
        ))
        GeometryReader { proxy in
            let w = max(proxy.size.width, 1), h = max(proxy.size.height, 1)
            let locations = points.map { CGPoint(x: $0.point.x * w, y: $0.point.y * h) }
            Canvas { context, bounds in
                context.withCGContext { SlideRenderer(presentation: presentation, slide: slide).draw(in: $0, size: bounds) }
                var scaled = points
                var guides = Path()
                for i in scaled.indices {
                    scaled[i].point = locations[i]
                    if scaled[i].isControl {
                        guides.move(to: locations[i])
                        guides.addLine(to: locations[scaled[i].kind == "1" ? i - 1 : i + 1])
                    }
                }
                context.stroke(guides, with: .color(.orange), lineWidth: 1)
                let line = Path(MotionPath.outline(scaled))
                context.stroke(line, with: .color(.blue), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            }
            .onTapGesture { location in
                save(points + [.init(lineTo: CGPoint(x: location.x / w, y: location.y / h))])
            }
            ForEach(locations.indices, id: \.self) { i in
                Circle().fill(points[i].isControl ? Color.orange : (i == 0 ? .green : .blue)).stroke(.white, lineWidth: 2)
                    .frame(width: 14, height: 14).padding(7).contentShape(Rectangle())
                    .position(x: min(max(0, locations[i].x), w), y: min(max(0, locations[i].y), h))
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("motion")).onChanged { gesture in
                        var moved = points
                        moved[i].point = CGPoint(x: gesture.location.x / w, y: gesture.location.y / h)
                        draft = moved
                    }.onEnded { _ in
                        if let draft { save(draft) }
                        draft = nil
                    })
                    .onTapGesture(count: 2) {
                        if points.count > 2 { save(points, removing: i) }
                    }
            }
        }
        .coordinateSpace(name: "motion")
        .aspectRatio(size, contentMode: .fit)
        .padding(8)
    }

    private func save(_ points: [MotionPath.Node], removing index: Int? = nil, curved: Bool? = nil) {
        var edited = path
        let size = presentation.slideSize.points
        guard let frame = slide.shapes.flatMap(\.flattened).first(where: { $0.shapeID == animation.shapeID })?.frame.points,
              size.width > 0, size.height > 0 else { return }
        let origin = CGPoint(x: frame.midX / size.width, y: frame.midY / size.height)
        edited.edit(points, removing: index, curved: curved, slideOrigin: origin)
        commit(edited)
    }
}
