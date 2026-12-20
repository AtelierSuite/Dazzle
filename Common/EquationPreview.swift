import DazzleEngine
import SwiftUI

struct EquationPreview: View {
    let input: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let layout = MathLayout(fontSize: 30, color: CGColor(gray: scheme == .dark ? 1 : 0, alpha: 1))
            let box = layout.box(for: MathEquation(linear: input))
            let scale = min(1, size.width / max(box.width, 1), size.height / max(box.ascent + box.descent, 1))
            context.withCGContext { cg in
                cg.translateBy(x: size.width / 2, y: size.height / 2)
                cg.scaleBy(x: scale, y: -scale)
                box.draw(in: cg, at: CGPoint(x: -box.width / 2, y: (box.descent - box.ascent) / 2))
            }
        }
    }
}
