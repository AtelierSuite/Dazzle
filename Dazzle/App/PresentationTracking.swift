import AppIntents
import DazzleEngine
import SwiftUI

struct PresentationTracking: ViewModifier {
    var presentation: Presentation
    var fileURL: URL?
    var slide: Int

    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        identified(content)
            .onAppear { remember(isCurrent: true) }
            .onDisappear { remember(isCurrent: false) }
            .onChange(of: scenePhase) { _, phase in
                guard let fileURL else { return }
                if phase == .active {
                    PresentationLibrary.makeCurrent(fileURL, showing: slide)
                } else if phase == .background {
                    remember(isCurrent: false)
                }
            }
            .onChange(of: slide) { _, number in
                if let fileURL { PresentationLibrary.show(slide: number, in: fileURL) }
            }
    }

    @ViewBuilder
    private func identified(_ content: Content) -> some View {
        if #available(iOS 27.3, *) {
            content.appEntityIdentifier(fileURL.map(PresentationEntity.entityIdentifier(for:)))
        } else {
            content
        }
    }

    private func remember(isCurrent: Bool) {
        guard let fileURL else { return }
        PresentationLibrary.remember(presentation, at: fileURL, isCurrent: isCurrent, showing: slide)
    }
}
