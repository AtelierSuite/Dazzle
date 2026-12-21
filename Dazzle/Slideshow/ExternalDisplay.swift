import DazzleEngine
import SwiftUI
import UIKit

/// Drives a connected display — AirPlay, or a cable — with the audience's
/// view of the slideshow, instead of a mirror of the device.
final class ExternalDisplaySceneDelegate: NSObject, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let host = UIHostingController(rootView: AudienceView(session: PresentationSession.shared, showsIdleBrand: true))
        host.view.backgroundColor = .black
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        PresentationSession.shared.externalDisplayConnected()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil
        PresentationSession.shared.externalDisplayDisconnected()
    }
}

/// What the audience sees: the current slide, as large as it goes, on black.
struct AudienceView: View {
    var session: PresentationSession
    /// Between slideshows, an external display shows the app's mark rather
    /// than nothing, so the presenter can tell it is connected.
    var showsIdleBrand = false
    /// Play buttons over paused media, on the screen that is touched.
    var showsMediaControls = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if session.isPresenting, let presentation = session.presentation, let slide = session.currentSlide {
                if !session.isBlanked {
                    ShowingSlideView(session: session, presentation: presentation, slide: slide)
                        .aspectRatio(presentation.slideSize.aspectRatio, contentMode: .fit)
                        .overlay {
                            MediaOverlay(
                                slide: slide, slideSize: presentation.slideSize.points, playback: session.media,
                                showsControls: showsMediaControls
                            )
                        }
                        .overlay { SlideMarks(session: session, interactive: showsMediaControls) }
                        .id(slide.id)
                        .overlay(alignment: .bottomTrailing) {
                            if session.showsCamera {
                                GeometryReader { area in
                                    if let box = slide.cameraFrame {
                                        let scale = area.size.width / max(1, presentation.slideSize.points.width)
                                        LiveCamera().frame(width: box.width * scale, height: box.height * scale)
                                            .position(x: box.midX * scale, y: box.midY * scale)
                                    } else {
                                        LiveCamera()
                                            .frame(width: area.size.width * 0.23, height: area.size.width * 0.15)
                                            .padding(12)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                    }
                                }.allowsHitTesting(false)
                            }
                        }
                        // Blanking fades; slides change with their own transitions.
                        .transition(.opacity)
                }
            } else if showsIdleBrand {
                VStack(spacing: 12) {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .font(.system(size: 64, weight: .light))
                    Text("ExternalDisplay.Idle")
                        .font(.title3)
                }
                .foregroundStyle(.white.opacity(0.35))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: session.isBlanked)
        .ignoresSafeArea()
        .persistentSystemOverlays(.hidden)
    }
}
